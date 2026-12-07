#!/usr/bin/env bash

# Copyright (c) 2021-2026 tteck
# Author: tteck (tteckster)
# License: MIT | https://github.com/community-scripts/ProxmoxVE/raw/main/LICENSE
# Source: https://github.com/juanfont/headscale

source /dev/stdin <<<"$FUNCTIONS_FILE_PATH"
color
verb_ip6
catch_errors
setting_up_container
network_check
update_os

fetch_and_deploy_gh_release "headscale" "juanfont/headscale" "binary"

prompt="${var_headscale_admin:-}"
[[ -n "$prompt" ]] || read -r -p "${TAB3}Would you like to add headscale-admin UI? <y/N> " prompt || true
hs_admin=0
[[ ${prompt,,} =~ ^(y|yes)$ ]] && hs_admin=1

hs_domain="${var_headscale_domain:-}"
[[ -n "$hs_domain" ]] || read -r -p "${TAB3}Public domain for Headscale (FQDN, blank = LAN-only): " hs_domain || true

hs_email=""
hs_derp_on=0
hs_tls_internal=0
[[ "${var_headscale_tls_internal:-}" =~ ^(y|yes|1|true)$ ]] && hs_tls_internal=1
if [[ -n "$hs_domain" ]]; then
  if [[ $hs_tls_internal -eq 0 ]]; then
    hs_email="${var_headscale_acme_email:-}"
    [[ -n "$hs_email" ]] || read -r -p "${TAB3}Email for Let's Encrypt certificates: " hs_email || true
  fi

  hs_derp="${var_headscale_derp:-}"
  [[ -n "$hs_derp" ]] || read -r -p "${TAB3}Enable the embedded DERP relay? <y/N> " hs_derp || true
  [[ ${hs_derp,,} =~ ^(y|yes)$ ]] && hs_derp_on=1
fi

msg_info "Configuring Headscale"
if [[ -n "$hs_domain" ]]; then
  sed -i "s|^server_url:.*|server_url: https://${hs_domain}|" /etc/headscale/config.yaml
  # MagicDNS base_domain must differ from the server_url domain
  hs_base_domain="ts.${hs_domain#*.}"
  [[ "$hs_base_domain" == "$hs_domain" ]] && hs_base_domain="ts.${hs_domain}"
  sed -i "s|base_domain:.*|base_domain: ${hs_base_domain}|" /etc/headscale/config.yaml
fi
if [[ $hs_derp_on -eq 1 ]]; then
  # The embedded DERP server needs TLS, so it rides on the https server_url above
  sed -i "s|^    enabled:.*|    enabled: true|" /etc/headscale/config.yaml
  sed -i "s|stun_listen_addr:.*|stun_listen_addr: \"0.0.0.0:3478\"|" /etc/headscale/config.yaml
fi
if [[ -z "$hs_domain" ]]; then
  # LAN-only: listen on all interfaces so the join line works from the network
  sed -i "s|^listen_addr:.*|listen_addr: 0.0.0.0:8080|" /etc/headscale/config.yaml
fi
msg_ok "Configured Headscale"

if [[ $hs_admin -eq 1 ]]; then
  fetch_and_deploy_gh_release "headscale-admin" "GoodiesHQ/headscale-admin" "prebuild" "latest" "/opt/headscale-admin" "admin.zip"
fi

if [[ -n "$hs_domain" || $hs_admin -eq 1 ]]; then
  msg_info "Configuring Caddy"
  $STD apt install -y caddy
  $STD caddy stop
  rm -f /etc/caddy/Caddyfile

  hs_tls_block=""
  hs_admin_block=""
  if [[ $hs_tls_internal -eq 1 ]]; then
    # Test mode: Caddy's own CA, no Let's Encrypt round-trip
    hs_tls_block="    tls internal"
  elif [[ -n "$hs_email" ]]; then
    hs_tls_block=$(cat <<EOF
    tls {
        email ${hs_email}
    }
EOF
)
  fi
  if [[ $hs_admin -eq 1 ]]; then
    hs_admin_block=$(cat <<'HANDLE'
    redir /admin /admin/
    handle_path /admin/* {
        root * /opt/headscale-admin
        encode gzip zstd

        header {
            X-Content-Type-Options nosniff
        }

        try_files {path} /opt/headscale-admin/index.html
        file_server
    }
HANDLE
)
  fi

  if [[ -n "$hs_domain" ]]; then
    # Public domain: Caddy obtains a Let's Encrypt certificate automatically
    cat <<EOF >/etc/caddy/Caddyfile
$hs_domain {
$hs_tls_block
$hs_admin_block
    reverse_proxy localhost:8080
}
EOF
  else
    # LAN-only with admin: plain HTTP on port 80
    cat <<EOF >/etc/caddy/Caddyfile
:80
$hs_admin_block
reverse_proxy localhost:8080
EOF
  fi

  caddy fmt --overwrite /etc/caddy/Caddyfile
  systemctl restart caddy
  msg_ok "Configured Caddy"
fi

msg_info "Starting service"
systemctl enable -q --now headscale
# The headscale CLI talks to the running server over its unix socket
hs_ready=0
for _ in {1..30}; do
  if headscale users list -o json >/dev/null 2>&1; then
    hs_ready=1
    break
  fi
  sleep 1
done
if [[ $hs_ready -ne 1 ]]; then
  msg_error "Headscale did not become ready in time"
  exit 1
fi
msg_ok "Service started"

msg_info "Creating first user and pre-auth key"
hs_user="home"
headscale users create "$hs_user" -o json >/dev/null 2>&1 || true
hs_uid=$(headscale users list -o json 2>/dev/null | awk -v want="$hs_user" '
  /"id"[[:space:]]*:/ { tmp=$0; gsub(/[^0-9]/, "", tmp); uid=tmp }
  index($0, "\"name\": \"" want "\"") { print uid; exit }
')
if [[ -z "$hs_uid" ]]; then
  msg_error "Could not create or find the Headscale user '${hs_user}'"
  exit 1
fi
hs_key=$(headscale preauthkeys create -u "$hs_uid" --expiration 24h --reusable 2>/dev/null || true)
if [[ -z "$hs_key" ]]; then
  msg_error "Could not create the Headscale pre-auth key"
  exit 1
fi

if [[ -n "$hs_domain" ]]; then
  hs_login_server="https://${hs_domain}"
else
  hs_login_server="http://${LOCAL_IP}:8080"
fi
umask 077
cat >/root/headscale-join.txt <<EOF
tailscale up --login-server ${hs_login_server} --authkey ${hs_key}
EOF
umask 064
msg_ok "Created user '${hs_user}' and a reusable pre-auth key"

motd_ssh
customize
cleanup_lxc
