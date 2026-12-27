# Deferred Apps - Package Builder
#
# Creates lightweight wrappers that appear as installed apps but only
# download the actual package on first launch via `nix build` or `nix-store --realise`.
#
# Key feature: Automatically detects executable names from nixpkgs metadata.
# Example: obs-studio -> "obs", discord -> "discord", vscode -> "code"
#
# Nested Packages: Supports dot-notation for nested package sets.
# Example: python313Packages.numpy, haskellPackages.pandoc
#
# Direct Package References: Pass actual package derivations instead of names.
# This enables using packages from custom nixpkgs instances with overlays,
# or packages pinned to your flake.lock.
#
# Terminal commands are normalized to lowercase for Unix convention.
# The actual binary name (from meta.mainProgram) is used internally.
#
# Usage:
#   mkDeferredApp { pname = "spotify"; }                            # Auto-detect exe
#   mkDeferredApp { pname = "python313Packages.numpy"; }            # Nested package
#   mkDeferredApp { pname = "my-app"; exe = "custom"; }             # Manual override
#   mkDeferredApp { package = pkgs.spotify; }                       # Direct package
#   mkDeferredApps [ "spotify" "discord" "python313Packages.numpy" ] # Multiple apps
#   mkDeferredPackages [ pkgs.spotify pkgs.discord ]                # Direct packages
#
# Icon Resolution:
#   Icons are resolved at BUILD TIME from the configured icon theme (Papirus-Dark
#   by default). The icon file is COPIED into the wrapper's output to avoid
#   pulling in the entire icon theme (~1GB) as a runtime dependency.
#
#   Benefits:
#   1. CI/CD compatibility - no derivation references at evaluation time
#   2. Icons work regardless of user's DE icon theme (e.g., Yaru lacks Spotify)
#   3. Minimal closure size (see docs/measurements.md)
#
#   The desktop file gets an absolute path to the copied icon in the output.
#
# Security:
#   - Free packages: Evaluated in pure mode (no environment variable influence)
#   - Unfree packages: Require explicit opt-in via `allowUnfree = true`
#   - GC roots: Only created with `gcRoot = true`
#
# Note for overlay/library users:
#   The wrapper script uses `notify-send` for download notifications.
#   If you're not using the NixOS module (which includes libnotify),
#   ensure libnotify is available in your environment for notifications to work.
#   The wrapper gracefully degrades if notify-send is unavailable.
{
  pkgs,
  lib,
  iconThemePackage ? pkgs.papirus-icon-theme,
  iconThemeName ? "Papirus-Dark",
  # false: desktop entries name their icon and the desktop has to find it. No icon
  # theme is needed to build them.
  resolveIcons ? true,
  # Extra help for the error about an unfree app by name. The modules name their options.
  unfreeAdvice ? "Set 'allowUnfree = true' to enable it (uses --impure).",
}:

let
  inherit (pkgs) runCommand writeText makeDesktopItem;

  # Read once, not for every app
  scripts = lib.genAttrs [
    "prelude"
    "directories"
    "quick"
    "running"
    "common"
    "open"
    "archive"
    "update"
    "package"
    "pname"
  ] (name: import ./lib/read-script.nix { inherit lib; } (./wrappers + "/${name}.sh"));

  # ===========================================================================
  # Input Validation
  # ===========================================================================

  # Validate a single segment of pname (between dots)
  validatePnameSegment =
    segment: pname:
    assert lib.assertMsg (segment != "") "deferred-apps: pname segment cannot be empty (got: ${pname})";
    assert lib.assertMsg (
      !(lib.hasInfix "/" segment)
    ) "deferred-apps: pname cannot contain '/' (got: ${pname})";
    assert lib.assertMsg (
      !(lib.hasInfix " " segment)
    ) "deferred-apps: pname cannot contain spaces (got: ${pname})";
    assert lib.assertMsg (
      !(lib.hasPrefix "-" segment)
    ) "deferred-apps: pname segment cannot start with '-' (got: ${pname})";
    segment;

  # Validate pname to catch common errors early
  # Supports both simple names ("hello") and nested packages ("python313Packages.numpy")
  validatePname =
    pname:
    let
      # Split by dots to validate each segment
      segments = lib.splitString "." pname;
      # Validate each segment
      validatedSegments = map (seg: validatePnameSegment seg pname) segments;
    in
    assert lib.assertMsg (pname != "") "deferred-apps: pname cannot be empty";
    assert lib.assertMsg (
      !(lib.hasPrefix "." pname)
    ) "deferred-apps: pname cannot start with '.' (got: ${pname})";
    assert lib.assertMsg (
      !(lib.hasSuffix "." pname)
    ) "deferred-apps: pname cannot end with '.' (got: ${pname})";
    # Force evaluation of all segment validations
    builtins.seq (builtins.deepSeq validatedSegments validatedSegments) pname;

  # A name taken from a path, such as baseNameOf (lib.getExe pkgs.gimp), still refers to
  # the package. The build of the launcher would download it.
  plainName = name: if lib.isString name then builtins.unsafeDiscardStringContext name else name;

  # The ID may be given with or without the .desktop suffix
  validateDesktopId =
    desktopId:
    let
      id = plainName (lib.removeSuffix ".desktop" desktopId);
    in
    assert lib.assertMsg (
      builtins.match "[^-/[:space:]][^/[:space:]]*" id != null
    ) "deferred-apps: desktopId must be a file name without spaces (got: '${desktopId}')";
    id;

  # ===========================================================================
  # Metadata Extraction (from nixpkgs, no build required)
  # ===========================================================================

  # Parse pname into attribute path segments
  # "python313Packages.numpy" -> ["python313Packages" "numpy"]
  # "hello" -> ["hello"]
  parsePname = pname: lib.splitString "." pname;

  # Get package by navigating nested attributes
  # Supports both simple ("hello") and nested ("python313Packages.numpy") paths
  getPackage =
    pname:
    let
      path = parsePname pname;
    in
    lib.attrByPath path null pkgs;

  # The same for an app of another flake. That flake can still have a name that
  # nixpkgs has removed, which is an error here.
  findPackage =
    pname:
    let
      result = builtins.tryEval (getPackage pname);
    in
    if result.success then result.value else null;

  # Validate package exists with helpful error
  requirePackage =
    pname:
    let
      pkg = getPackage pname;
    in
    if pkg == null then throw (notFoundMessage pname) else pkg;

  # The launcher of a set could never download anything
  refuseSet =
    pname: pkg:
    if pkg == null || lib.isDerivation pkg then
      pkg
    else
      throw ''
        deferred-apps: '${pname}' in nixpkgs is not a package. It may be a set of packages.
        The name of a package in a set has a dot, for example "kdePackages.kate".
        If one of your overlays replaces '${pname}', set the 'package' of the app.
        In the modules, this is an option of extraApps.<name>.'';

  notFoundMessage =
    pname:
    let
      similar = similarNames pkgs (parsePname pname);
    in
    ''
      deferred-apps: Package '${pname}' not found in nixpkgs.
      ${
        if similar == [ ] then
          "Check the spelling."
        else
          "Similar names: ${lib.concatStringsSep ", " similar}"
      }
      For an app from somewhere else, set its 'package', or its 'flakeRef' and 'exe'.
      In the modules, these are options of extraApps.<name>.
    '';

  # Names in `set` that could be meant by a path that does not exist. For a nested
  # one, the first part that is wrong counts.
  similarNames =
    set: path:
    let
      name = lib.head path;
      lower = lib.toLower name;
      names = lib.attrNames set;
      sameLetters = lib.filter (other: lib.toLower other == lower) names;
      # With so few letters, one wrong one gives too many names
      close =
        if lib.stringLength name <= 3 then
          lib.sortOn lib.stringLength (lib.filter (lib.hasPrefix lower) names)
        else
          lib.filter (lib.strings.levenshteinAtMost 1 name) names;
    in
    if !lib.isAttrs set then
      [ ]
    else if set ? ${name} then
      lib.optionals (lib.length path > 1) (
        map (other: "${name}.${other}") (similarNames set.${name} (lib.tail path))
      )
    else
      # Names of removed packages still exist, but fail. Checks only the few that
      # are shown, because each one has to be evaluated.
      lib.filter (other: (builtins.tryEval (lib.isAttrs set.${other})).value) (
        lib.take 6 (lib.unique (sameLetters ++ close))
      );

  unfreeMessage = pname: "deferred-apps: Package '${pname}' is unfree. ${unfreeAdvice}";

  # Extract mainProgram from package meta (e.g., obs-studio -> "obs")
  # This is evaluated lazily - no package build is triggered
  # Without mainProgram, the last part of a nested name is the better guess:
  # kdePackages.kate -> "kate"
  getMainProgram =
    pname: plainName ((requirePackage pname).meta.mainProgram or (lib.last (parsePname pname)));

  # Whether a license is unfree, as nixpkgs decides it. nixpkgs can combine licenses:
  # AND [ gpl3Plus unfree ] has no `free` of its own.
  isLicenseUnfree =
    license:
    if license ? licenses then
      (if license.operator or "AND" == "OR" then lib.all else lib.any) isLicenseUnfree license.licenses
    else if license ? license then
      isLicenseUnfree license.license || isLicenseUnfree (license.exception or { })
    else
      !(license.free or true);

  # Check if a package is unfree. In a list of licenses, one unfree license is enough.
  isDerivationUnfree = pkg: lib.any isLicenseUnfree (lib.toList (pkg.meta.license or [ ]));

  # What the setting keepDrv means for a package
  keepsRecipe = keepDrv: pkg: if keepDrv == "unfree" then isDerivationUnfree pkg else keepDrv;
  # The .drv file and all it needs, but not the outputs
  recipeOf = pkg: builtins.unsafeDiscardOutputDependency pkg.drvPath;

  # ===========================================================================
  # Package Derivation Helpers (for direct package references)
  # ===========================================================================

  # Helper: takeWhile implementation (not in nixpkgs lib)
  # Takes elements from a list while predicate is true
  takeWhile =
    pred: list:
    let
      go =
        acc: xs:
        if xs == [ ] then
          acc
        else
          let
            head = builtins.head xs;
            tail = builtins.tail xs;
          in
          if pred head then go (acc ++ [ head ]) tail else acc;
    in
    go [ ] list;

  # Extract pname from a package derivation
  # Falls back to name parsing if pname is not available
  #
  # Handles edge cases:
  # - Packages with pname attribute (most common)
  # - Packages where name = "hello-2.12.1" → "hello"
  # - Packages where name starts with number like "7zip-24.08" → "7zip"
  # - Packages like "2048-in-terminal-1.0" → "2048-in-terminal"
  getPnameFromPackage =
    pkg:
    pkg.pname or (
      let
        name = pkg.name or "unknown";
        # Split on "-" and take parts that don't look like versions
        # A version part is one that:
        # - Contains a dot and starts with digits (e.g., "2.12.1", "24.08")
        # - OR starts with digits followed by version suffix (e.g., "2rc1", "1alpha")
        # Note: Bare numbers like "2048" are NOT considered versions
        parts = lib.splitString "-" name;
        isVersionPart =
          p:
          builtins.match "[0-9]+[.][0-9]+(.*)" p != null
          || builtins.match "[0-9]+(rc|alpha|beta|pre|post)[0-9]*" p != null;
        nonVersionParts = takeWhile (p: !isVersionPart p) parts;
        result = lib.concatStringsSep "-" nonVersionParts;
        # Fallback to full name if no non-version parts found
        # This handles edge cases like a package named just "1.0" (unlikely but safe)
      in
      if result == "" then name else result
    );

  # Nix knows the store path of a content-addressed package only after the build. Until
  # then, and for every package that depends on it, `outPath` is a placeholder.
  hasStorePath =
    pkg: builtins.match "/[0-9a-z]{52}" (builtins.unsafeDiscardStringContext pkg.outPath) == null;

  # Extract mainProgram from a package derivation
  getMainProgramFromPackage = pkg: plainName (pkg.meta.mainProgram or (getPnameFromPackage pkg));

  # Extract description from a package derivation
  getDescriptionFromPackage = pkg: pkg.meta.description or "Application";

  # ===========================================================================
  # String Utilities
  # ===========================================================================

  # "foo" -> "Foo"
  capitalize =
    s:
    let
      first = lib.substring 0 1 s;
      rest = lib.substring 1 (-1) s;
    in
    lib.toUpper first + rest;

  # "obs-studio" -> "Obs Studio"
  toDisplayName =
    pname:
    lib.pipe pname [
      (lib.splitString "-")
      (map capitalize)
      (lib.concatStringsSep " ")
    ];

  # NAME="value" for a shell script. The shell does not expand anything in value.
  toShellAssignment =
    name: value:
    let
      escaped = lib.escape [ "\\" "\"" "$" "`" ] value;
    in
    ''${name}="${escaped}"'';

  # builtins.toJSON for one attribute set. It would turn a set with an `outPath`
  # into nothing but that path.
  toJSONObject =
    attrs:
    "{${
      lib.concatStringsSep "," (
        lib.mapAttrsToList (name: value: "${builtins.toJSON name}:${builtins.toJSON value}") attrs
      )
    }}";

  # A duration such as "60d" (h, d or w), or a number of days -> hours
  durationToHours =
    option: value:
    let
      parts = if lib.isString value then builtins.match durationPattern value else null;
      number = lib.toIntBase10 (lib.head parts);
    in
    if builtins.isInt value && value > 0 then
      value * 24
    else
      assert lib.assertMsg (parts != null)
        "deferred-apps: ${option} must be a number of days, or a duration such as \"12h\", \"60d\" or \"8w\" (got: ${builtins.toJSON value})";
      number
      * {
        h = 1;
        d = 24;
        w = 7 * 24;
      }
      .${lib.elemAt parts 1};
  durationPattern = "([1-9][0-9]{0,4})([hdw])";

  # Category of apps that do not set one. The category of the real package is
  # unknown without downloading it. "Utility" is one of the registered main
  # categories, which menus need to place an entry.
  defaultCategories = [ "Utility" ];

  # ===========================================================================
  # Desktop Entries
  # ===========================================================================

  # Text as a value of a desktop entry: always one line, backslashes escaped
  toDesktopString =
    text:
    lib.trim (
      lib.replaceStrings [ "\\" "\r\n" "\n" "\r" "\t" ] [ "\\\\" " " " " " " " " ] (toString text)
    );

  # The reverse, for values that come from a desktop entry
  fromDesktopString = lib.replaceStrings [ "\\\\" "\\s" "\\n" "\\t" "\\r" ] [ "\\" " " " " " " " " ];

  # Desktop entries separate the values of a list with semicolons
  validateDesktopList =
    option: values:
    let
      invalid = lib.filter (lib.hasInfix ";") values;
    in
    assert lib.assertMsg (invalid == [ ])
      "deferred-apps: ${option} cannot contain ';', use one list item for each value (got: '${lib.head invalid}')";
    values;

  # Arguments for an Exec line. Field codes such as %U keep their meaning.
  toExecArgs = lib.concatMapStrings (
    arg:
    assert lib.assertMsg (
      builtins.match "([^%]|%[%fFuUick])*" arg != null
    ) "deferred-apps: write '%%' for a percent sign in the args of an action (got: '${arg}')";
    " "
    + (
      if builtins.match "[A-Za-z0-9%@_+=:,./-]+" arg != null then
        arg
      else
        toDesktopString ''"${lib.escape [ "\\" "\"" "$" "`" ] arg}"''
    )
  );

  # Text of a desktop entry -> { <section> = { <key> = <raw value>; }; }
  # Translated keys such as Name[de] are left out.
  parseDesktopEntry =
    text:
    (lib.foldl'
      (
        acc: line:
        let
          parts = lib.splitString "=" line;
          key = lib.trim (lib.head parts);
        in
        if lib.hasPrefix "[" line then
          acc // { section = lib.removeSuffix "]" (lib.removePrefix "[" (lib.trim line)); }
        else if lib.length parts < 2 || lib.hasPrefix "#" line || lib.hasInfix "[" key then
          acc
        else
          acc
          // {
            sections = acc.sections // {
              ${acc.section} = (acc.sections.${acc.section} or { }) // {
                ${key} = lib.trim (lib.concatStringsSep "=" (lib.tail parts));
              };
            };
          }
      )
      {
        section = "";
        sections = { };
      }
      (lib.splitString "\n" text)
    ).sections;

  # The desktop entry that a package generates with makeDesktopItem, parsed.
  # Its text is known at evaluation, so nothing is built or downloaded. Other packages
  # ship it as a file. For them this uses `known`, the entries from getKnownEntries.
  #
  # Some packages have entries for several programs, so this prefers the one
  # that starts exe. Returns { } if it is not clear which entry is the right one.
  getDesktopEntry =
    exe: known: pkg:
    let
      items = lib.toList (pkg.desktopItems or [ ]) ++ lib.toList (pkg.desktopItem or [ ]);
      texts = map (item: builtins.unsafeDiscardStringContext item.text) (
        lib.filter (item: lib.isAttrs item && lib.isString (item.text or null)) items
      );
      # Some packages have more entries, such as a hidden one for a URL scheme
      visible = lib.filter (
        entry: entry ? "Desktop Entry" && (entry."Desktop Entry".NoDisplay or "false") != "true"
      ) (map parseDesktopEntry texts);
      result = builtins.tryEval (builtins.deepSeq visible visible);
      own = if result.success then result.value else [ ];
      entries = if own != [ ] then own else known;
      startsExe = entry: getExecArgs exe (entry."Desktop Entry".Exec or "") != null;
      fallback = if lib.length entries == 1 then lib.head entries else { };
    in
    lib.findFirst startsExe fallback entries;

  # What the scripts have found out about the apps in nixpkgs, by name
  getKnown =
    file: default:
    let
      found = lib.importJSON file;
    in
    pname: found.${pname} or found.${lib.last (parsePname pname)} or default;

  # The name under which the lists below have a package. Usually its pname, but some apps
  # share one: `netgen` makes 3D meshes, and netgen-vlsi, a tool for circuits, has the same
  # pname. For these names, lib/shared-names.json has the attributes that the lists know.
  # null: the lists have another app of this name. Written by scripts/update-shared-names.py.
  getKnownName =
    let
      shared = lib.importJSON ./lib/shared-names.json;
      about =
        package:
        let
          read = value: builtins.tryEval (builtins.deepSeq value value);
          homepage = read (lib.toLower (lib.removeSuffix "/" (toString (package.meta.homepage or ""))));
          description = read (toString (package.meta.description or ""));
        in
        lib.filter (value: value != false && value != "") [
          homepage.value
          description.value
        ];
      isSame = package: attr: lib.intersectLists (about (findPackage attr)) (about package) != [ ];
      programOf = package: (builtins.tryEval (package.meta.mainProgram or null)).value;
      # Transmission has a package for GTK and one for Qt, which start different programs
      choose =
        package: pname: attrs:
        let
          same = lib.filter (isSame package) attrs;
          fits = attr: programOf (findPackage attr) == programOf package;
        in
        if lib.length same == 1 then
          lib.head same
        else
          lib.findFirst fits (if lib.elem pname same then pname else null) same;
    in
    package: pname: if shared ? ${pname} then choose package pname shared.${pname} else pname;

  # The ID of an app, such as org.gnome.Calculator, or null. Desktops find the entry of a
  # window by it. Written by scripts/update-app-ids.py.
  getAppId = getKnown ./lib/app-ids.json null;

  # The desktop entries in the files of a package, parsed and without the hidden ones.
  # Written by scripts/update-desktop-entries.py.
  getKnownEntries = getKnown ./lib/desktop-entries.json [ ];

  # The entries from getKnownEntries that fit an app. The scripts do not know which program
  # the launcher starts. testdisk only has the entry of QPhotoRec, a second program.
  #
  # An entry for exe is used as a whole. If only the names agree, such as MPlayer with
  # gmplayer, its texts are right, but its arguments and file types are for the other one.
  fitKnownEntries =
    exe: names: entries:
    let
      # gimp-3.2, djview4 and xournalpp-wrapper start the same app
      programOf =
        exec:
        let
          program = lib.toLower (baseNameOf (lib.head (lib.splitString " " exec)));
          parts = builtins.match "(.*[a-z+])([-_]?[0-9][0-9.]*|[-_](wrapper|launcher))" program;
        in
        if parts == null then program else lib.head parts;
      startsApp = exec: programOf exec == programOf exe;
      plain =
        name:
        lib.concatStrings (
          lib.filter lib.isString (
            builtins.split "[^a-z0-9]" (lib.replaceStrings [ "+" ] [ "p" ] (lib.toLower name))
          )
        );
      withExe =
        section:
        if startsApp (section.Exec or "") then
          section
          // {
            Exec = lib.concatStringsSep " " ([ exe ] ++ lib.tail (lib.splitString " " section.Exec));
          }
        else
          section;
      fit =
        entry:
        let
          main = entry."Desktop Entry";
        in
        if startsApp main.Exec then
          [ (lib.mapAttrs (_: withExe) entry) ]
        else if lib.elem (plain main.Name) (map plain names) then
          [
            {
              "Desktop Entry" = removeAttrs main [
                "Exec"
                "Terminal"
                "MimeType"
                "Actions"
              ];
            }
          ]
        else
          [ ];
      isExact = entry: getExecArgs exe entry."Desktop Entry".Exec != null;
      sorted = lib.partition isExact entries;
    in
    lib.concatMap fit (sorted.right ++ sorted.wrong);

  # The arguments after the program of an Exec line, or null if the line starts
  # another program than exe
  getExecArgs =
    exe: exec:
    let
      words = lib.splitString " " exec;
    in
    if baseNameOf (lib.head words) == exe then
      lib.concatMapStrings (word: " ${word}") (lib.tail words)
    else
      null;

  # ===========================================================================
  # Build-time Icon Resolution
  # ===========================================================================

  # Directory of the icon theme.
  #
  # The Papirus package depends on GTK, Qt and Python, which would be about 170 MiB
  # to download before the first launcher can be built. It only moves its source to
  # share/icons, so take the icons from the source. A changed package (other folder
  # colors, patches, ...) is used as it is, like every other theme.
  iconThemePath =
    let
      attrs = iconThemePackage.drvAttrs or { };
      isStep =
        name:
        builtins.match "pre[A-Z].*|post[A-Z].*|.*Phases?|patches|sourceRoot|buildCommand" name != null;
      steps = lib.filter (
        name:
        isStep name
        && !lib.elem attrs.${name} [
          null
          ""
          [ ]
        ]
      ) (lib.attrNames attrs);
      isPlainCopy =
        # It can also be the path of a package
        lib.isDerivation iconThemePackage
        && lib.getName iconThemePackage == "papirus-icon-theme"
        && lib.isDerivation (iconThemePackage.src or null)
        # A directory, not an archive that has to be unpacked
        && lib.elem (iconThemePackage.src.outputHashMode or "flat") [
          "recursive"
          "nar"
        ]
        && steps == [ "installPhase" ]
        && builtins.match ".*\n *mv [^\n]*Papirus\\* \\$out/share/icons\n.*" attrs.installPhase != null
        && !lib.hasInfix "papirus-folders -" attrs.installPhase;
    in
    if !resolveIcons then
      ""
    else if isPlainCopy then
      "${iconThemePackage.src}/${iconThemeName}"
    else
      "${iconThemePackage}/share/icons/${iconThemeName}";

  # Icon sizes to search, in order of preference
  # 64x64 is ideal for app launchers, scalable SVGs are good too
  iconSizesList = "64x64 scalable 48x48 128x128 96x96 256x256 32x32 24x24 22x22 16x16";

  # ===========================================================================
  # Public API
  # ===========================================================================

  # Create a single deferred application
  #
  # Two modes of operation:
  #
  # MODE 1: By package name (pname)
  #   Looks up the package in the module's nixpkgs and uses `nix build` at runtime.
  #   Best for: Simple cases where you want packages from the default nixpkgs.
  #
  #   Required:
  #     pname       - nixpkgs attribute name (e.g., "spotify", "obs-studio")
  #                   Supports nested packages with dot notation:
  #                   "python313Packages.numpy", "haskellPackages.pandoc", etc.
  #
  # MODE 2: Direct package reference (package)
  #   Uses the provided package derivation directly. At runtime, realizes the
  #   derivation using `nix-store --realise`. The package is NOT built at system
  #   build time - only the .drv file is captured.
  #   Best for: Packages from custom nixpkgs instances, overlays, or flake.lock pinning.
  #
  #   Required:
  #     package     - A package derivation (e.g., pkgs-unstable.spotify)
  #
  # Optional (auto-detected from package metadata):
  #   exe                   - executable name (from meta.mainProgram)
  #   desktopName           - display name (generated from pname)
  #   description           - app description (from meta.description)
  #   icon                  - icon name or path for desktop entry (auto-resolved from theme)
  #   categories            - freedesktop.org categories (defaults to those of the package, or ["Utility"])
  #   mimeTypes             - file types and URL schemes the app can open
  #   keywords              - extra search terms for the launcher
  #   actions               - right-click actions: { <id> = { name = "..."; args = [ "..." ]; }; }
  #   startupWMClass        - window class of the app, to group its windows (defaults to exe)
  #   desktopId             - name of the .desktop file (defaults to pname)
  #   flakeRef              - flake reference for nix build (only used with pname, defaults to "nixpkgs")
  #   createTerminalCommand - create terminal command symlink (defaults to true)
  #   allowUnfree           - allow unfree packages (enables --impure for pname mode, defaults to false)
  #   gcRoot                - create GC root to prevent garbage collection (defaults to false)
  #   cliOnly               - skip desktop file and icon generation (defaults to false)
  #   keepDrv               - keep the .drv closure of the package, so that it can be built again
  #                           after a garbage collection: true, false, or "unfree" (default) for
  #                           unfree packages, which no cache has (only used with package)
  #   recipeInLauncher      - whether the launcher refers to the .drv closure that keepDrv keeps
  #                           (defaults to true). The modules set false and keep it elsewhere
  #   keepFor               - like gcRoot, but only until the app was not started for this long:
  #                           a number of days or "12h", "60d", "8w" (defaults to null). The
  #                           launcher only renews the date of the root. Removing old ones needs
  #                           the timer of the modules
  #   updates               - "wait" for the download of an update, or start the old version and
  #                           download in the "background" (only used with package, defaults to "wait")
  #   updatesMaxAge         - with "background", wait for an update that is missing for longer than
  #                           this, a duration like keepFor (defaults to 7)
  #   openAfterDownload     - "always", or "ask" with an Open button in a notification if the
  #                           download took more than 45 seconds (defaults to "always", no effect with cliOnly)
  #
  # Optional (downloads):
  #   confirmDownload       - "never", "ask" before each download, or "metered" to ask only if
  #                           NetworkManager calls the connection metered (defaults to "never").
  #                           Looking up the size contacts the binary cache
  #   minFreeSpaceMb        - refuse a download that would leave less free space (defaults to 0, off)
  #
  # Optional (internal):
  #   archiveDir            - directory in which a service keeps compressed copies, see
  #                           modules/keep-compressed.nix (defaults to null; not with pname)
  #
  # Optional (notifications):
  #   notificationDetail    - "full", or "generic" to leave out the name and icon of the app
  #                           (defaults to "full"). This only changes what is on the screen: logs,
  #                           the Nix store and network traffic still show which app was started
  #
  # Desktop entry:
  #   If the package generates its desktop entry with makeDesktopItem, the name,
  #   file types, actions etc. are taken from there unless set explicitly. That
  #   data is available at evaluation, without downloading the package.
  #
  # Icon Resolution:
  #   Icons are resolved at BUILD TIME to absolute paths from the configured
  #   icon theme (Papirus-Dark by default). This ensures icons display correctly
  #   regardless of the user's selected icon theme (e.g., Yaru doesn't include
  #   third-party app icons like Spotify, Discord, etc.).
  #
  mkDeferredApp =
    {
      pname ? null,
      package ? null,
      pnameOverride ? null, # Override the derived pname (for extraApps with package mode)
      exe ? null,
      desktopName ? null,
      description ? null,
      icon ? null,
      categories ? null,
      mimeTypes ? null,
      keywords ? null,
      actions ? null,
      startupWMClass ? null,
      desktopId ? null,
      flakeRef ? "nixpkgs",
      createTerminalCommand ? true,
      allowUnfree ? false,
      gcRoot ? false,
      showNotification ? true,
      cliOnly ? null,
      confirmDownload ? "never",
      minFreeSpaceMb ? 0,
      notificationDetail ? "full",
      keepDrv ? "unfree",
      recipeInLauncher ? true,
      keepFor ? null,
      updates ? "wait",
      updatesMaxAge ? 7,
      openAfterDownload ? "always",
      archiveDir ? null,
    }:
    assert lib.assertOneOf "deferred-apps: confirmDownload" confirmDownload [
      "never"
      "ask"
      "metered"
    ];
    assert lib.assertOneOf "deferred-apps: notificationDetail" notificationDetail [
      "full"
      "generic"
    ];
    assert lib.assertOneOf "deferred-apps: keepDrv" keepDrv [
      true
      false
      "unfree"
    ];
    assert lib.assertOneOf "deferred-apps: updates" updates [
      "wait"
      "background"
    ];
    assert lib.assertOneOf "deferred-apps: openAfterDownload" openAfterDownload [
      "always"
      "ask"
    ];
    assert lib.assertMsg (!(gcRoot && keepFor != null))
      "deferred-apps: set either gcRoot = true (keep the app forever) or keepFor (until it was not used for that time), not both";
    assert keepFor == null || durationToHours "keepFor" keepFor > 0;
    assert durationToHours "updatesMaxAge" updatesMaxAge > 0;
    assert lib.assertMsg (
      builtins.isInt minFreeSpaceMb && minFreeSpaceMb >= 0
    ) "deferred-apps: minFreeSpaceMb must be a whole number of at least 0";
    let
      cliOnlyBool = if cliOnly == null then false else cliOnly;
      showNotificationBool = if showNotification == null then true else showNotification;
      # ===========================================================================
      # Mode Detection and Validation
      # ===========================================================================

      # Determine which mode we're in
      hasPackage = package != null;
      hasPname = pname != null;
      # Apps by name are looked up at every launch, so there is no version to wait for
      updatesInBackground = hasPackage && updates == "background";
      # Terminal programs have no window that could take the keyboard
      asksToOpen = openAfterDownload == "ask" && !cliOnlyBool;
      hasGcRoot = gcRoot || keepFor != null;

      # Validate: must have exactly one of pname or package
      # The `mode` variable is used in the derivation to force assertion evaluation
      mode =
        assert lib.assertMsg (
          hasPackage || hasPname
        ) "deferred-apps: Must provide either 'pname' or 'package'";
        assert lib.assertMsg (
          !(hasPackage && hasPname)
        ) "deferred-apps: Cannot provide both 'pname' and 'package'. Use one or the other.";
        # The launcher looks the app up by its name
        assert lib.assertMsg (
          hasPackage || pnameOverride == null
        ) "deferred-apps: 'pnameOverride' only works with 'package', not with 'pname'.";
        if hasPackage then "package" else "pname";

      # ===========================================================================
      # Package Mode: Direct derivation reference
      # ===========================================================================

      # Extract metadata from the package derivation
      # Guard these to avoid errors when package is null
      pkgPname = if hasPackage then getPnameFromPackage package else "";
      pkgExe =
        if hasPackage then
          (if exe != null then plainName exe else getMainProgramFromPackage package)
        else
          "";
      pkgDescription =
        if hasPackage then
          (if description != null then description else getDescriptionFromPackage package)
        else
          "";
      pkgIsUnfree = if hasPackage then isDerivationUnfree package else false;

      # Capture paths for runtime realization
      #
      # CRITICAL: We store paths as PLAIN STRINGS (no Nix context).
      # This keeps .drv files OUT of the system closure entirely!
      # The exception is keepDrv, by default for unfree packages: it makes the .drv and everything needed to build
      # it part of the closure, but not the outputs, so nothing is built early. The modules do that
      # outside of the launcher, see modules/keep-recipes.nix.
      #
      # How it works at runtime:
      # 1. nix-store -r <outPath> fetches from binary cache (works for nixpkgs)
      # 2. If that fails and .drv exists locally, nix-store --realise <drvPath>
      # 3. If both fail, show helpful error message
      #
      # For packages from standard nixpkgs: cache.nixos.org has them, so step 1 works.
      # For custom packages: user likely evaluated locally, so .drv exists for step 2.
      #
      # This is a major improvement over the previous appendContext approach which
      # pulled ALL transitive .drv files into the system closure.
      #
      # Multi-output packages can keep their executables in the "bin" output, so
      # use the same output as lib.getExe. An output picked by the user is kept.
      pkgDrvPath = builtins.unsafeDiscardStringContext package.drvPath;
      pkgOutPath =
        assert lib.assertMsg (hasStorePath (lib.getBin package))
          "deferred-apps: '${validatedPname}' is content-addressed or depends on such a package. Its store path is not known before it is built, so it cannot be deferred.";
        builtins.unsafeDiscardStringContext (lib.getBin package).outPath;

      # "" if it is unknown. An app by name has none: what a launch looks up can
      # differ from the package here.
      pkgVersion =
        if hasPackage then builtins.unsafeDiscardStringContext (toString (lib.getVersion package)) else "";

      # ===========================================================================
      # Pname Mode: Lookup by attribute name
      # ===========================================================================

      # Validate pname if provided
      # For package mode with pnameOverride, use the override for desktop file naming
      # This allows extraApps.spotify-unstable.package to create spotify-unstable.desktop
      validatedPname =
        if pnameOverride != null then
          validatePname pnameOverride
        else if hasPname then
          validatePname pname
        else
          pkgPname;

      # Get metadata from nixpkgs lookup
      pnameExe = if exe != null then plainName exe else getMainProgram validatedPname;
      pnamePackage =
        if flakeRef == "nixpkgs" then
          refuseSet validatedPname (getPackage validatedPname)
        else
          findPackage validatedPname;
      pnameDescription =
        if description != null then
          description
        else if pnamePackage == null then
          "Application"
        else
          getDescriptionFromPackage pnamePackage;
      # Assume free for unknown packages
      pnameIsUnfree = hasPname && pnamePackage != null && isDerivationUnfree pnamePackage;

      # ===========================================================================
      # Common Logic (both modes)
      # ===========================================================================

      # Select the right values based on mode
      finalExe = if hasPackage then pkgExe else pnameExe;
      finalDescription = if hasPackage then pkgDescription else pnameDescription;
      packageIsUnfree = if hasPackage then pkgIsUnfree else pnameIsUnfree;

      # Terminal command is the user-facing symlink name
      # Normalized to lowercase for Unix convention
      terminalCommand = lib.toLower finalExe;

      # ===========================================================================
      # Desktop Entry
      # ===========================================================================

      sourcePackage = if hasPackage then package else pnamePackage;
      sourceEntry =
        if cliOnlyBool || sourcePackage == null then
          { }
        else
          getDesktopEntry finalExe (lib.optionals isKnownApp knownEntries) sourcePackage;
      sourceMain = sourceEntry."Desktop Entry" or { };
      sourceText =
        key: if sourceMain.${key} or "" == "" then null else fromDesktopString sourceMain.${key};
      sourceList =
        key:
        map fromDesktopString (lib.filter (x: x != "") (lib.splitString ";" (sourceMain.${key} or "")));
      # The first value that is not null
      firstOf = values: lib.findFirst (value: value != null) null values;

      # Another flake can use the name for something else, and another program of the
      # package has another ID and another entry
      isKnownApp =
        flakeRef == "nixpkgs"
        && (exe == null || sourcePackage != null && finalExe == getMainProgramFromPackage sourcePackage);
      knownName = if hasPackage then getKnownName package pkgPname else validatedPname;
      knownAppId = if isKnownApp && knownName != null then getAppId knownName else null;
      # The window class in an entry is often only right on X11. The file name of the entry
      # is the ID on Wayland, and the launcher has another file name.
      knownEntries =
        map
          (
            entry:
            entry
            // {
              "Desktop Entry" =
                removeAttrs entry."Desktop Entry" [ "MimeType" ]
                // lib.optionalAttrs (knownAppId != null) { StartupWMClass = toDesktopString knownAppId; };
              # Not in the entry in the menu, see filesItem
              fileTypes = entry."Desktop Entry".MimeType or "";
            }
          )
          (
            lib.optionals (knownName != null) (
              fitKnownEntries finalExe [ knownName sourcePname finalExe ] (getKnownEntries knownName)
            )
          );

      sourcePname = if hasPackage then pkgPname else validatedPname;

      # An app the user renamed (spotify-unstable) needs a name of its own
      isRenamed = pnameOverride != null && hasPackage && pnameOverride != pkgPname;
      # On one line, as the menu shows it
      finalDesktopName = fromDesktopString (
        toDesktopString (firstOf [
          desktopName
          (if isRenamed then null else sourceText "Name")
          (toDisplayName validatedPname)
        ])
      );

      finalDesktopId = validateDesktopId (if desktopId != null then desktopId else validatedPname);

      desktopExec = "@out@/libexec/deferred-${validatedPname}";
      sourceExecArgs = getExecArgs finalExe (sourceMain.Exec or "");
      finalMimeTypes =
        if mimeTypes != null then validateDesktopList "mimeTypes" mimeTypes else sourceList "MimeType";
      # An app that opens files or URLs has to receive them
      desktopExecArgs =
        if sourceExecArgs == null then
          " %U"
        else if mimeTypes != null && !lib.hasInfix "%" sourceExecArgs then
          "${sourceExecArgs} %U"
        else
          sourceExecArgs;

      # What the wrapper gets from a click on the entry without a file to open, such as
      # "--name firefox". "" also if a value is not known here (%i, %c, %k) or quoted.
      menuArgs =
        let
          words = lib.filter (
            word:
            !lib.elem word [
              ""
              "%f"
              "%F"
              "%u"
              "%U"
            ]
          ) (lib.splitString " " desktopExecArgs);
          isUnclear =
            word:
            lib.any (char: lib.hasInfix char word) [
              "%"
              "\""
              "'"
              "\\"
            ];
        in
        if cliOnlyBool || lib.any isUnclear words then "" else lib.concatStringsSep " " words;

      sourceActions = lib.filterAttrs (_: action: action != null) (
        lib.genAttrs (sourceList "Actions") (
          id:
          let
            action = sourceEntry."Desktop Action ${id}" or { };
            args = getExecArgs finalExe (action.Exec or "");
          in
          if args == null || !(action ? Name) then
            null
          else
            {
              name = action.Name;
              exec = desktopExec + args;
            }
        )
      );
      finalActions =
        if actions != null then
          lib.mapAttrs (_: action: {
            name = toDesktopString action.name;
            exec = desktopExec + toExecArgs (action.args or [ ]);
          }) actions
        else
          sourceActions;

      # Security: Check unfree status
      # For package mode: unfree packages work directly (no --impure needed for nix-store --realise)
      # For pname mode: unfree packages need --impure with NIXPKGS_ALLOW_UNFREE
      needsImpure = if hasPackage then false else (packageIsUnfree && allowUnfree);

      # A path literal (./icon.png) is copied to the store
      iconText = if builtins.isPath icon then "${icon}" else icon;
      iconIsAbsolutePath = icon != null && lib.hasPrefix "/" iconText;
      sourceIcon = sourceText "Icon";
      # Icon names to search for, best first
      iconNames =
        if icon != null then
          [
            (plainName iconText)
            finalExe
          ]
        else
          lib.unique (
            lib.optional (sourceIcon != null && !lib.hasInfix "/" sourceIcon) sourceIcon
            ++ [
              validatedPname
              finalExe
            ]
          );

      # ===========================================================================
      # Manifest
      # ===========================================================================

      # What other programs can know about this app without running its wrapper,
      # also installed as share/deferred-apps/apps.d/<name>.json. Changing or
      # removing a field needs a new schema number. Fields that do not apply are
      # null. No string carries context, so neither the package nor its .drv file
      # enters the closure of a user of this.
      manifest =
        lib.mapAttrs
          (_: value: if lib.isString value then builtins.unsafeDiscardStringContext value else value)
          {
            schema = 1;
            name = validatedPname;
            displayName = finalDesktopName;
            inherit mode;
            gcRoot = hasGcRoot;
            keepForHours = if keepFor == null then null else durationToHours "keepFor" keepFor;
            updates = if updatesInBackground then "background" else "wait";
            outPath = if hasPackage then pkgOutPath else null;
            drvPath = if hasPackage then pkgDrvPath else null;
            flakeRef = if hasPackage then null else flakeRef;
            attr = if hasPackage then null else pname;
            exe = finalExe;
            desktopId = if cliOnlyBool then null else "${finalDesktopId}.desktop";
            cliOnly = cliOnlyBool;
          }
        // lib.optionalAttrs (archiveDir != null) {
          # Exists while the app can be unpacked without a download
          compressedCopy = "${archiveDir}/ready/${baseNameOf pkgOutPath}";
        };

      # ===========================================================================
      # Wrapper Scripts
      # ===========================================================================

      # The scripts live in ./wrappers, see ./wrappers/prelude.sh for how the
      # parts fit together. Everything the scripts need to know is passed as a
      # shell variable; to add an option, add a variable here. The scripts see it
      # with the prefix _deferred_, see ./wrappers/common.sh.
      wrapperConfig = {
        PNAME = validatedPname;
        DISPLAY_NAME = finalDesktopName;
        EXE = finalExe;
        GC_ROOT = if hasGcRoot then "1" else "0";
        KEEP_FOR = if keepFor != null then "1" else "0";
        SHOW_NOTIFICATION = if showNotificationBool then "1" else "0";
        NOTIFICATION_DETAIL = notificationDetail;
        CONFIRM_DOWNLOAD = confirmDownload;
        MIN_FREE_SPACE_MB = toString minFreeSpaceMb;
        OPEN_AFTER_DOWNLOAD = if asksToOpen then "ask" else "always";
        MENU_ARGS = menuArgs;
      }
      // (
        if hasPackage then
          # Strategy for fetching the package:
          # 1. nix-store -r <OUT_PATH> - fetches from binary cache (fast!)
          # 2. If that fails and the .drv exists locally, nix-store --realise <DRV_PATH>
          # 3. If both fail, show a helpful error
          {
            DRV_PATH = if recipeInLauncher && keepsRecipe keepDrv package then recipeOf package else pkgDrvPath;
            OUT_PATH = pkgOutPath;
            UPDATES = updates;
            ARCHIVE_DIR = if archiveDir == null then "" else archiveDir;
          }
          // lib.optionalAttrs updatesInBackground {
            VERSION = pkgVersion;
            UPDATES_MAX_AGE = toString (durationToHours "updatesMaxAge" updatesMaxAge * 3600);
          }
        else
          {
            FLAKE_REF = flakeRef;
            NEEDS_IMPURE = if needsImpure then "1" else "0";
          }
      );

      # @icon@ is replaced at build time, when the icon is resolved
      wrapperScript = writeText "deferred-${validatedPname}-wrapper-${mode}" (
        lib.concatStringsSep "\n" (
          [
            "#!/bin/sh"
            "# With comments: https://github.com/WitteShadovv/deferred-apps/tree/main/wrappers"
            scripts.prelude
            (lib.concatLines (
              lib.mapAttrsToList (name: toShellAssignment "_deferred_${name}") wrapperConfig
              ++ [ ''_deferred_ICON="@icon@"'' ]
            ))
            scripts.directories
          ]
          ++ lib.optional hasPackage scripts.quick
          ++ [
            scripts.running
            scripts.common
          ]
          ++ lib.optional asksToOpen scripts.open
          ++ lib.optional (hasPackage && archiveDir != null) scripts.archive
          ++ lib.optional updatesInBackground scripts.update
          ++ [
            (if hasPackage then scripts.package else scripts.pname)
          ]
        )
      );

      # Create the .desktop file
      desktopItem = makeDesktopItem {
        name = finalDesktopId;
        exec = desktopExec + desktopExecArgs;
        icon = "@icon@";
        comment = toDesktopString (firstOf [
          description
          (sourceText "Comment")
          finalDescription
        ]);
        desktopName = toDesktopString finalDesktopName;
        genericName = if sourceText "GenericName" == null then null else sourceMain.GenericName;
        categories =
          if categories != null then
            validateDesktopList "categories" categories
          else if sourceList "Categories" != [ ] then
            sourceList "Categories"
          else
            defaultCategories;
        mimeTypes = finalMimeTypes;
        keywords = map toDesktopString (
          if keywords != null then validateDesktopList "keywords" keywords else sourceList "Keywords"
        );
        actions = finalActions;
        # A terminal program started without a terminal would be invisible
        terminal = sourceMain.Terminal or "false" == "true";
        startupNotify = true;
        startupWMClass = toDesktopString (firstOf [
          startupWMClass
          (sourceText "StartupWMClass")
          knownAppId
          finalExe
        ]);
      };

      # The file types that the user did not ask for. An entry in the menu with them could
      # take a file type away from an installed app, because desktops go by the alphabet.
      # So they get an entry of their own, which menus do not show. The modules install it
      # in a way that installed apps win, see lib/open-with.nix.
      fileTypes =
        if mimeTypes != null || !lib.hasInfix "%" desktopExecArgs then
          [ ]
        else
          # LibreOffice has one entry for each of its programs, and all start the same one
          lib.unique (
            lib.concatMap (entry: lib.filter (x: x != "") (lib.splitString ";" entry.fileTypes)) (
              lib.optionals (sourceEntry ? fileTypes) knownEntries
            )
          );
      filesItem = makeDesktopItem {
        name = finalDesktopId;
        exec = desktopExec + desktopExecArgs;
        icon = "@icon@";
        desktopName = toDesktopString finalDesktopName;
        noDisplay = true;
        mimeTypes = map toDesktopString fileTypes;
        terminal = sourceMain.Terminal or "false" == "true";
        startupNotify = true;
      };

      # Validation: unfree check for pname mode
    in
    assert lib.assertMsg (hasPackage || !packageIsUnfree || allowUnfree) (unfreeMessage validatedPname);
    assert lib.assertMsg (!createTerminalCommand || !lib.hasInfix "/" finalExe)
      "deferred-apps: The executable '${finalExe}' of '${validatedPname}' contains '/', so it cannot be a terminal command. Set 'exe' to a plain name or 'createTerminalCommand = false'.";
    # The version makes an update visible to tools that compare two systems
    runCommand
      "deferred-${validatedPname}${
        # The name of a package without pname can still contain it
        lib.optionalString (
          pkgVersion != "" && !lib.hasSuffix "-${pkgVersion}" validatedPname
        ) "-${pkgVersion}"
      }"
      (
        (lib.optionalAttrs (!cliOnlyBool) (
          { inherit desktopItem; } // lib.optionalAttrs (fileTypes != [ ]) { inherit filesItem; }
        ))
        // {
          # Without this, lib.getName guesses where the version starts and is wrong
          # for "v1.2" and "2048-in-terminal"
          pname = "deferred-${validatedPname}";
          version = pkgVersion;
          inherit
            validatedPname
            wrapperScript
            terminalCommand
            finalExe
            finalDesktopId
            mode # Force evaluation of mode (triggers validation assertions)
            ;
          iconThemePath = if cliOnlyBool then "" else iconThemePath;
          iconSizes = iconSizesList;
          userIcon = if iconIsAbsolutePath then iconText else "";
          createTerminal = if createTerminalCommand then "1" else "";
          # One name per line
          iconNames = lib.concatLines iconNames;
          cliOnlyStr = if cliOnlyBool then "1" else "";
          manifestJson = toJSONObject manifest;

          meta = {
            description = toDesktopString finalDescription;
            # A real installation of the same app wins over the wrapper, in any
            # order and without a file collision
            priority = lib.meta.defaultPriority + 5;
          }
          // lib.optionalAttrs (sourcePackage != null && sourcePackage ? meta.homepage) {
            inherit (sourcePackage.meta) homepage;
          }
          // lib.optionalAttrs createTerminalCommand { mainProgram = terminalCommand; };

          # The manifest, for other Nix code. `package` is the real package, or
          # null in pname mode; using it as a string pulls it into the closure.
          passthru.deferred = manifest // {
            inherit package;
          };
        }
      )
      ''
        find_icon() {
          local icon_name="$1"
          local size ext icon_path found

          for size in $iconSizes; do
            for ext in svg png; do
              icon_path="$iconThemePath/$size/apps/$icon_name.$ext"
              if [ -f "$icon_path" ]; then
                printf '%s\n' "$icon_path"
                return 0
              fi
            done
          done

          # Themes order their directories differently, for example apps/64.
          # Only app icons count: "bottom" is also the name of a toolbar arrow.
          found=$(find -L "$iconThemePath" -path '*/apps/*' \( -name "$icon_name.svg" -o -name "$icon_name.png" \) 2>/dev/null | sort | sed -n 1p)
          if [ -n "$found" ]; then
            printf '%s\n' "$found"
            return 0
          fi

          return 1
        }

        mkdir -p "$out/libexec"
        if [ -z "$cliOnlyStr" ]; then
          mkdir -p "$out/share/applications" "$out/share/icons"
        fi

        # Resolve and copy icon
        RESOLVED_ICON=""
        if [ -n "$cliOnlyStr" ]; then
          :
        elif [ -n "$userIcon" ]; then
          if [[ "$userIcon" == "$NIX_STORE"/* && -f "$userIcon" ]]; then
            # Copy it, a reference would add the whole package of the icon
            iconFile=$(basename "$userIcon")
            case "$iconFile" in
              *.*) RESOLVED_ICON="$out/share/icons/$validatedPname.''${iconFile##*.}" ;;
              *) RESOLVED_ICON="$out/share/icons/$validatedPname" ;;
            esac
            cp "$userIcon" "$RESOLVED_ICON"
          else
            # Outside the store the path only has to exist at runtime
            RESOLVED_ICON="$userIcon"
          fi
        elif [ -z "$iconThemePath" ]; then
          RESOLVED_ICON="''${iconNames%%$'\n'*}"
        else
          # Try to find icon in theme
          THEME_ICON=""
          while IFS= read -r icon_name && [ -n "$icon_name" ]; do
            if THEME_ICON=$(find_icon "$icon_name"); then
              break
            fi
          done <<<"$iconNames"

          if [ -n "$THEME_ICON" ]; then
            # Copy icon to our output to avoid depending on the entire theme package
            # The theme would add about 1 GB to the closure, the icon a few KiB
            # Keep the extension: desktops choose the image loader by it
            RESOLVED_ICON="$out/share/icons/$validatedPname.''${THEME_ICON##*.}"
            cp "$THEME_ICON" "$RESOLVED_ICON"
          else
            # No icon found - use name and hope DE can resolve it
            RESOLVED_ICON="''${iconNames%%$'\n'*}"
            echo "WARNING: Icon '$RESOLVED_ICON' not found in theme. Desktop may show missing icon." >&2
          fi
        fi

        # ===========================================================================
        # Create the wrapper script
        # ===========================================================================
        # The icon ends up between double quotes, see toShellAssignment
        ESCAPED_ICON=$(printf '%s' "$RESOLVED_ICON" | sed 's/[\\"$`]/\\&/g')
        substitute "$wrapperScript" "$out/libexec/deferred-$validatedPname" \
          --replace-fail '@icon@' "$ESCAPED_ICON"
        chmod +x "$out/libexec/deferred-$validatedPname"

        # ===========================================================================
        # Create the .desktop file
        # ===========================================================================
        if [ -z "$cliOnlyStr" ]; then
          substitute "$desktopItem/share/applications/$finalDesktopId.desktop" \
                     "$out/share/applications/$finalDesktopId.desktop" \
            --replace-fail '@out@' "$out" \
            --replace-fail '@icon@' "$RESOLVED_ICON"
        fi
        if [ -n "''${filesItem:-}" ]; then
          mkdir -p "$out/share/deferred-apps-files"
          substitute "$filesItem/share/applications/$finalDesktopId.desktop" \
                     "$out/share/deferred-apps-files/$finalDesktopId.desktop" \
            --replace-fail '@out@' "$out" \
            --replace-fail '@icon@' "$RESOLVED_ICON"
        fi

        # ===========================================================================
        # Create the manifest
        # ===========================================================================
        mkdir -p "$out/share/deferred-apps/apps.d"
        printf '%s\n' "$manifestJson" > "$out/share/deferred-apps/apps.d/$validatedPname.json"

        # ===========================================================================
        # Create terminal command symlink (optional)
        # ===========================================================================
        if [ -n "$createTerminal" ]; then
          mkdir -p "$out/bin"
          ln -s "$out/libexec/deferred-$validatedPname" "$out/bin/$terminalCommand"
          # Scripts and documentation use the original spelling (Telegram)
          if [ "$finalExe" != "$terminalCommand" ]; then
            ln -s "$out/libexec/deferred-$validatedPname" "$out/bin/$finalExe"
          fi
        fi
      '';

  # ===========================================================================
  # Collision Detection
  # ===========================================================================
  #
  # Each app in a list can be:
  #   - A string (package name)
  #   - An attrset with { pname?, package?, pnameOverride?, exe?, desktopId?,
  #     cliOnly?, createTerminalCommand? }, and `source`: where the app was
  #     configured, for the error message
  #
  # Values can be null (from module submodule defaults), which means "auto-detect"

  # What an app is called in all the places where names can clash
  getAppNames =
    app:
    let
      hasPackage = (app.package or null) != null;
      hasPnameOverride = (app.pnameOverride or null) != null;
      # pnameOverride > pname > derived from package
      pname =
        if hasPnameOverride then
          app.pnameOverride
        else if hasPackage then
          getPnameFromPackage app.package
        else
          app.pname or app;
      # explicit > package metadata > pname lookup
      exe =
        if (app.exe or null) != null then
          plainName app.exe
        else if hasPackage then
          getMainProgramFromPackage app.package
        else
          getMainProgram pname;
    in
    {
      inherit pname;
      # The lowercase name. If the original spelling clashes, this clashes too.
      terminalCommand = lib.toLower exe;
      desktopId =
        if (app.desktopId or null) != null then
          plainName (lib.removeSuffix ".desktop" app.desktopId)
        else
          pname;
      source =
        app.source or (
          if hasPnameOverride && hasPackage then
            "extraApps (package)"
          else if hasPackage then
            "package"
          else
            "pname"
        );
    };

  # List the names in `apps` that several apps share, null if there are none
  formatDuplicates =
    field: apps:
    let
      grouped = builtins.groupBy (names: names.${field}) (map getAppNames apps);
      duplicates = lib.filterAttrs (_: names: lib.length names > 1) grouped;
      formatApp = names: "'${names.pname}' (${names.source})";
    in
    if duplicates == { } then
      null
    else
      lib.concatStringsSep "\n" (
        lib.mapAttrsToList (
          name: names: "  '${name}' -> ${lib.concatMapStringsSep ", " formatApp names}"
        ) duplicates
      );

  # Detect duplicate terminal commands in a list of apps
  # Returns an error message if duplicates found, null otherwise
  detectTerminalCollisions =
    apps:
    let
      duplicates = formatDuplicates "terminalCommand" (
        lib.filter (app: app.createTerminalCommand or true) apps
      );
    in
    if duplicates == null then
      null
    else
      ''
        deferred-apps: Terminal command collision detected!
        Multiple packages would create the same terminal command:
        ${duplicates}
        Fix: Set 'createTerminalCommand = false' for some packages, or use 'exe' to override.
      '';

  # The same for wrapper names, which also name the manifest and the GC root
  detectNameCollisions =
    apps:
    let
      duplicates = formatDuplicates "pname" apps;
    in
    if duplicates == null then
      null
    else
      ''
        deferred-apps: App name collision detected!
        Multiple packages would create a wrapper with the same name:
        ${duplicates}
        Fix: Remove one of them, or give it a name of its own: with 'extraApps.<name>.package' in the
        modules, with 'package' and 'pnameOverride' in mkDeferredApp.
      '';

  # The same for .desktop files
  detectDesktopCollisions =
    apps:
    let
      isDesktopApp =
        app:
        let
          cliOnly = app.cliOnly or null;
        in
        cliOnly == null || !cliOnly;
      duplicates = formatDuplicates "desktopId" (lib.filter isDesktopApp apps);
    in
    if duplicates == null then
      null
    else
      ''
        deferred-apps: Desktop file collision detected!
        Multiple packages would create the same .desktop file:
        ${duplicates}
        Fix: Set another 'desktopId' for one of them.
      '';

  # Returns the first error message of all checks, null if there are no
  # collisions. Apps with the same name usually clash everywhere, so the name
  # comes first.
  detectCollisions =
    apps:
    lib.findFirst (message: message != null) null [
      (detectNameCollisions apps)
      (detectTerminalCollisions apps)
      (detectDesktopCollisions apps)
    ];

in
{
  inherit
    mkDeferredApp
    detectTerminalCollisions
    detectCollisions
    # Export helper functions for advanced use cases
    getPnameFromPackage
    getMainProgramFromPackage
    getDescriptionFromPackage
    isDerivationUnfree
    # For the modules
    hasStorePath
    keepsRecipe
    recipeOf
    getPackage
    findPackage
    getAppNames
    durationToHours
    durationPattern
    # For the tests: where icons are taken from, and error messages
    iconThemePath
    notFoundMessage
    unfreeMessage
    ;

  # Create multiple deferred apps from a list of package names
  # Validates that no collisions exist
  mkDeferredApps =
    pnames:
    let
      appConfigs = map (pname: { inherit pname; }) pnames;
      collision = detectCollisions appConfigs;
    in
    assert lib.assertMsg (collision == null) collision;
    map (pname: mkDeferredApp { inherit pname; }) pnames;

  # Create multiple deferred apps with a custom flake reference
  mkDeferredAppsFrom =
    flakeRef: pnames:
    let
      appConfigs = map (pname: { inherit pname; }) pnames;
      collision = detectCollisions appConfigs;
    in
    assert lib.assertMsg (collision == null) collision;
    map (pname: mkDeferredApp { inherit pname flakeRef; }) pnames;

  # Create multiple deferred apps with full configuration
  # Takes a list of attribute sets, each with pname/package and optional overrides
  mkDeferredAppsAdvanced =
    appConfigs:
    let
      collision = detectCollisions appConfigs;
    in
    assert lib.assertMsg (collision == null) collision;
    map mkDeferredApp appConfigs;

  # Create multiple deferred apps from a list of package derivations
  # This is the package-mode equivalent of mkDeferredApps
  # Validates that no collisions exist
  mkDeferredPackages =
    packages:
    let
      appConfigs = map (package: { inherit package; }) packages;
      collision = detectCollisions appConfigs;
    in
    assert lib.assertMsg (collision == null) collision;
    map (package: mkDeferredApp { inherit package; }) packages;
}
