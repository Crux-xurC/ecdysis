#!/bin/sh
# A stand-in for a REPL, for the tests: one command a line, answered with
# the markers Xipe Totec's languages print.
#   probe              -> XT_READY
#   ok ID VALUE        -> ID's result VALUE (and ID's variable is bound)
#   need REF ID VALUE  -> as `ok` when REF is bound in this process, else an error
#   fail ID            -> XT_ERROR_ID crash boom
#   segv ID            -> says so, then dies by SIGSEGV, as C code called through a REPL can
#   hang ID            -> never answers
#   quit               -> exit 0
bound=" "
result() { printf 'XT_BEGIN_%s\nrepr=exact\ntype=int\ncompare=none\ndisplay=%s\nXT_END_%s\n' "$1" "$2" "$1"; bound="$bound$1 "; }
while IFS= read -r line; do
  set -- $line
  case "$1" in
    probe) echo XT_READY ;;
    ok) result "$2" "$3" ;;
    need) case "$bound" in *" $2 "*) result "$3" "$4" ;; *) echo "XT_ERROR_$3 crash unbound xt_$2" ;; esac ;;
    fail) echo "XT_ERROR_$2 crash boom" ;;
    segv) echo "fatal: $2 writes through a null pointer"; kill -SEGV $$ ;;
    hang) sleep 100 ;;
    quit) exit 0 ;;
  esac
done
