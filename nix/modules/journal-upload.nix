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
    path = [ pkgs.curl ];

    # The position moves only after a batch is accepted. A failed batch is sent
    # again, so a cut connection can duplicate at most one batch.
    script = ''
      cursor="$STATE_DIRECTORY/cursor"
      next="$RUNTIME_DIRECTORY/next"
      batch="$RUNTIME_DIRECTORY/batch"

      while true; do
        rm -f "$next"
        if [ -s "$cursor" ]; then
          cp "$cursor" "$next"
        fi
        journalctl --quiet --cursor-file="$next" --lines=+5000 --output=export > "$batch"
        if [ -s "$batch" ]; then
          curl --silent --show-error --fail --max-time 60 --output /dev/null \
            --request POST --upload-file "$batch" \
            --header "Content-Type: application/vnd.fdo.journal" \
            --header "VL-Extra-Fields: log_source=journald" \
            "https://victorialogs.${config.lab.domain}/insert/journald/upload"
          cp "$next" "$cursor.new"
          mv "$cursor.new" "$cursor"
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
