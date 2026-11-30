# source me: opens the isolated Debug build on the Sample Library Map with the first List entry's card (-MapCardNode)
R=./rclick
OPENAPP=${0:A:h:h}/kit/openapp.sh; NL=0   # through LaunchServices, never exec the binary; one log per launch
start() { caffeinate -d -u -t 300 & NL=$((NL + 1)); P=$(zsh $OPENAPP ./h5-debug/AirPadMacA.app h5/app-$NL.log -ApplePersistenceIgnoreState YES "$@") || return 1; sleep 12; $R winmove $P 0 60 >/dev/null; $R winsize $P 1350 840 >/dev/null; [[ $($R has $P sidebar.today) == no ]] && { $R click $P toolbar.sidebar >/dev/null; sleep 1 }; $R click $P sidebar.sample >/dev/null; sleep 1.5 }
