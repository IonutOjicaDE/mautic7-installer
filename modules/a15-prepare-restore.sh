#!/bin/bash

[[ -n "$RESTORE_BACKUP" ]] || return 0

# These are trusted archives created by this installer on Debian hosts.
install -d -m 0755 /var/www
restore_stage=$(mktemp -d /var/www/.mautic-restore.XXXXXX)
tar -tzf "$RESTORE_BACKUP" --quoting-style=escape > "$restore_stage/entries"
awk '
  /(^|\/)\.\.($|\/)/ { exit 1 }
  $0 != "manifest" && $0 != "database.sql" && $0 !~ /^mautic\// { exit 1 }
' "$restore_stage/entries" || fail 'Unexpected paths in the backup archive.'
tar -tvzf "$RESTORE_BACKUP" --numeric-owner --quoting-style=escape |
  awk 'substr($0,1,1) !~ /^[-dl]$/ { invalid=1 } END { exit invalid }' ||
  fail 'The backup contains unsupported file types.'
(
  umask 022
  tar -xzf "$RESTORE_BACKUP" --keep-old-files --no-same-permissions -C "$restore_stage"
)
[[ -f "$restore_stage/database.sql" && ! -L "$restore_stage/database.sql" &&
   -s "$restore_stage/database.sql" && -d "$restore_stage/mautic" &&
   -f "$restore_stage/mautic/bin/console" && -f "$restore_stage/mautic/vendor/autoload.php" &&
   -f "$restore_stage/mautic/config/local.php" ]] || fail 'Incomplete Mautic backup.'
while IFS= read -r -d '' link; do
  target=$(realpath -m -- "$link")
  [[ $(readlink -- "$link") != /* && "$target" == "$restore_stage/mautic/"* ]] ||
    fail 'The archive contains an external symbolic link.'
done < <(find "$restore_stage/mautic" -type l -print0)
