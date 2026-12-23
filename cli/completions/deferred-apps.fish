set -l commands status list size fetch clean doctor
complete -c deferred-apps -f
complete -c deferred-apps -s h -l help -d "Show help"
complete -c deferred-apps -n "not __fish_seen_subcommand_from $commands" -a "status list" -d "Show which apps are downloaded"
complete -c deferred-apps -n "not __fish_seen_subcommand_from $commands" -a size -d "Ask the caches for download sizes"
complete -c deferred-apps -n "not __fish_seen_subcommand_from $commands" -a fetch -d "Download apps now"
complete -c deferred-apps -n "not __fish_seen_subcommand_from $commands" -a clean -d "Remove GC roots"
complete -c deferred-apps -n "not __fish_seen_subcommand_from $commands" -a doctor -d "Look for problems"
complete -c deferred-apps -n "__fish_seen_subcommand_from status list size fetch clean" -a "(deferred-apps __names 2>/dev/null)"
complete -c deferred-apps -n "__fish_seen_subcommand_from status list size doctor" -l json -d "Print JSON"
complete -c deferred-apps -n "__fish_seen_subcommand_from status list doctor" -l online -d "Use the network"
complete -c deferred-apps -n "__fish_seen_subcommand_from size fetch clean" -l all -d "All apps"
complete -c deferred-apps -n "__fish_seen_subcommand_from clean" -l stale -d "Links without a use"
complete -c deferred-apps -n "__fish_seen_subcommand_from clean" -s y -l yes -d "Do not ask"
