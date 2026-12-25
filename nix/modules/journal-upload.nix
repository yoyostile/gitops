{ config, ... }:

{
  # Ships the journal to VictoriaLogs, so a copy survives the host.
  services.journald.upload = {
    enable = true;
    settings.Upload = {
      # The daemon appends /upload, and port 19532 when the URL names none.
      URL = "https://victorialogs.${config.lab.domain}:443/insert/journald";
      # "-" disables client certificates. Unset, an https URL makes the daemon
      # look for a key pair that does not exist.
      ServerKeyFile = "-";
      ServerCertificateFile = "-";
      TrustedCertificateFile = "/etc/ssl/certs/ca-certificates.crt";
      Header = "VL-Extra-Fields: log_source=journald";
    };
  };

  # The first upload sends the whole backlog in one request and saves its
  # position only when that request succeeds. A backlog that takes longer than
  # Traefik's 60s read timeout would restart from the beginning forever, so a
  # new host starts at the current end of the journal.
  systemd.services.systemd-journal-upload.preStart = ''
    state="$STATE_DIRECTORY/state"
    if [ ! -s "$state" ]; then
      cursor=$(journalctl --quiet --lines=1 --output=cat --show-cursor | sed -n 's/^-- cursor: //p' | tail -n 1)
      if [ -n "$cursor" ]; then
        echo "LAST_CURSOR=$cursor" > "$state"
      fi
    fi
  '';
}
