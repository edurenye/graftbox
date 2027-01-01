# shellcheck shell=sh
# Login shells reset PATH without /usr/local/sbin, where the docker shim is.
case ":$PATH:" in
  *:/opt/graftbox/shim:*) ;;
  *) PATH="/opt/graftbox/shim:$PATH"; export PATH ;;
esac
