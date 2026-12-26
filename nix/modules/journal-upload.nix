{ config, pkgs, ... }:

{
  # Ships the journal to VictoriaLogs, so a copy survives the host.
  #
  # Not systemd-journal-upload: it sends its whole backlog in one request and
  # saves its position only at the end, so a backlog that hits Traefik's 60s read
  # timeout restarts forever. It also aborts large uploads over HTTP/2.
  systemd.services.journal-upload = {
    description = "Upload the journal to VictoriaLogs";
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    startLimitIntervalSec = 0;
    path = [
      pkgs.curl
      pkgs.diffutils
      pkgs.findutils
      pkgs.gnugrep
    ];

    # The position moves only after a batch is accepted. A failed batch is sent
    # again, so a cut connection can duplicate at most one batch.
    #
    # journalctl reads parts of every file it opens, gigabytes per call on a
    # host with little RAM. So archived files are opened only if they changed
    # since the last pass that reached the end of the journal.
    #
    # If journald rotates between the listing and the read, the new active file
    # hides unread entries in the one just archived, and the position would move
    # past them. Such a pass is thrown away.
    #
    # The files are passed as a directory of links, because journalctl skips an
    # unreadable or damaged file in a directory but fails on one named with --file.
    script = ''
      cursor="$STATE_DIRECTORY/cursor"
      next="$RUNTIME_DIRECTORY/next"
      batch="$RUNTIME_DIRECTORY/batch"
      seen="$STATE_DIRECTORY/seen"
      started="$RUNTIME_DIRECTORY/started"
      list="$RUNTIME_DIRECTORY/list"
      selected="$RUNTIME_DIRECTORY/selected"
      journal="/var/log/journal/$(cat /etc/machine-id)"
      limit=5000

      list_all() {
        find "$journal" -name '*.journal*' -printf '%i %p\n' > "$1.unsorted"
        sort "$1.unsorted" > "$1"
      }

      while true; do
        rm -f "$next"
        if [ -s "$cursor" ]; then
          cp "$cursor" "$next"
        fi

        touch "$started"
        list_all "$list.before"
        changed=()
        if [ -s "$cursor" ] && [ -e "$seen" ]; then
          # ctime, because archiving renames the file.
          changed=("(" -not -name '*@*' -o -cnewer "$seen" ")")
        fi
        find "$journal" -name '*.journal*' "''${changed[@]}" > "$list"
        mapfile -t files < "$list"
        if [ "''${#files[@]}" -eq 0 ]; then
          echo "no journal files in $journal" >&2
          exit 1
        fi

        rm -rf "$selected"
        mkdir "$selected"
        ln --symbolic --target-directory="$selected" "''${files[@]}"
        journalctl --quiet --directory="$selected" --cursor-file="$next" --lines="+$limit" --output=export > "$batch"

        list_all "$list.after"
        if ! cmp --silent "$list.before" "$list.after"; then
          sleep 1
          continue
        fi

        if [ -s "$batch" ]; then
          curl --silent --show-error --fail --max-time 60 --output /dev/null \
            --request POST --upload-file "$batch" \
            --header "Content-Type: application/vnd.fdo.journal" \
            --header "VL-Extra-Fields: log_source=journald" \
            "https://victorialogs.${config.lab.domain}/insert/journald/upload"
          cp "$next" "$cursor.new"
          mv "$cursor.new" "$cursor"
        fi
        if [ "$(grep --text --count '^__CURSOR=' "$batch")" -lt "$limit" ]; then
          cp --preserve=timestamps "$started" "$seen"
        fi
        sleep 5
      done
    '';

    serviceConfig = {
      Restart = "always";
      RestartSec = 10;
      DynamicUser = true;
      SupplementaryGroups = [ "systemd-journal" ];
      StateDirectory = "journal-upload";
      RuntimeDirectory = "journal-upload";
      ProtectHome = true;
      PrivateDevices = true;
      ProtectKernelTunables = true;
      ProtectControlGroups = true;
      RestrictAddressFamilies = [
        "AF_UNIX"
        "AF_INET"
        "AF_INET6"
      ];
    };
  };
}
