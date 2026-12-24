# Options that existed in development versions only. Setting one of them stops the
# rebuild and says what to do instead.
#
# lib.mkRemovedOptionModule does not work for the options of a single app.
{ lib }:

let
  fixedText = "The text of notifications can no longer be changed. `notificationDetail = \"generic\"` leaves out the name of the app, `showNotification = false` turns notifications off.";
  perApp = {
    notificationTitle = fixedText;
    notificationBody = fixedText;
    preDownloadCheck = "To decide about downloads, use `confirmDownload = \"ask\"` or `minFreeSpaceMb`.";
    offline = "To be asked before a download, use `confirmDownload = \"ask\"`. To forbid downloads for a launch or a session, set the environment variable DEFERRED_APPS_OFFLINE=1.";
    openAfterDownloadThreshold = "The limit is fixed: `openAfterDownload = \"ask\"` asks after downloads of more than 45 seconds.";
  };
  global = perApp // {
    preload = "Install the app normally, or run `deferred-apps fetch NAME` ahead of time.";
  };

  mkOptions = lib.mapAttrs (
    _: _:
    lib.mkOption {
      visible = false;
      default = null;
      # Whatever it is set to, only `messages` looks at it
      apply = _: null;
    }
  );
in
{
  options = mkOptions global;
  perAppOptions = mkOptions perApp;

  # One message for each removed option that is set
  #
  # Usage: messages "programs.deferredApps." options
  messages =
    prefix: options:
    lib.concatLists (
      lib.mapAttrsToList (
        name: advice:
        lib.optional (
          options ? ${name} && options.${name}.highestPrio < (lib.mkOptionDefault null).priority
        ) "The option `${prefix}${name}` was removed. ${advice}"
      ) global
    );
}
