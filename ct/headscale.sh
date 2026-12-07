#!/usr/bin/env bash
_cs_boot="${COMMUNITY_SCRIPTS_CORE_DIR:-$(dirname "${BASH_SOURCE[0]}")/../../core}/core/build.func"
# shellcheck disable=SC1090
source "$_cs_boot" 2>/dev/null || source <(curl -fsSL "${COMMUNITY_SCRIPTS_CORE_URL:-https://raw.githubusercontent.com/community-scripts/core/main}/core/build.func")
# Copyright (c) 2021-2026 tteck
# Author: tteck (tteckster)
# License: MIT | https://github.com/community-scripts/ProxmoxVE/raw/main/LICENSE
# Source: https://github.com/juanfont/headscale

APP="Headscale"
var_tags="${var_tags:-tailscale}"
var_cpu="${var_cpu:-1}"
var_ram="${var_ram:-512}"
var_disk="${var_disk:-2}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"
var_tun="${var_tun:-yes}"

export var_headscale_domain="${var_headscale_domain:-}"
export var_headscale_acme_email="${var_headscale_acme_email:-}"
export var_headscale_derp="${var_headscale_derp:-}"
# Pre-answer the headscale-admin UI prompt; only exported values reach the container
export var_headscale_admin="${var_headscale_admin:-}"
# Test-only switch: serve a fake domain over Caddy's internal CA, skipping Let's Encrypt
export var_headscale_tls_internal="${var_headscale_tls_internal:-}"

header_info "$APP"
variables
color
catch_errors

function update_script() {
  header_info
  check_container_storage
  check_container_resources
  if [[ ! -d /etc/headscale ]]; then
    msg_error "No ${APP} Installation Found!"
    exit
  fi
  if [[ -f /opt/${APP}_version.txt ]]; then
    mv /opt/"${APP}_version.txt" ~/.headscale
  fi

  if check_for_gh_release "headscale" "juanfont/headscale"; then
    msg_info "Stopping Service"
    systemctl stop headscale
    msg_ok "Stopped Service"

    create_backup /etc/headscale/config.yaml /etc/caddy/Caddyfile

    fetch_and_deploy_gh_release "headscale" "juanfont/headscale" "binary"
    fetch_and_deploy_gh_release "headscale-admin" "GoodiesHQ/headscale-admin" "prebuild" "latest" "/opt/headscale-admin" "admin.zip"

    restore_backup

    msg_info "Starting Service"
    systemctl enable -q --now headscale
    msg_ok "Started Service"
    msg_ok "Updated successfully!"
  fi
  exit
}

start
build_container
description

msg_ok "Completed successfully!\n"
echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"

hs_join_cmd=$(pct exec "$CTID" -- cat /root/headscale-join.txt 2>/dev/null || true)
if [[ -n "$hs_join_cmd" ]]; then
  echo -e "${INFO}${YW}Join a node to the tailnet with the command below (also saved in the container at /root/headscale-join.txt):${CL}"
  echo -e "${GATEWAY}${BGN}${hs_join_cmd}${CL}"
fi

if pct exec "$CTID" -- test -d /opt/headscale-admin 2>/dev/null; then
  hs_admin_url="http://${IP}/admin/"
  if [[ "$hs_join_cmd" == *"--login-server https://"* ]]; then
    hs_domain="${hs_join_cmd#*--login-server https://}"
    hs_admin_url="https://${hs_domain%% *}/admin/"
  fi
  echo -e "${INFO}${YW}headscale-admin: ${hs_admin_url}${CL}"
fi

if [[ "$hs_join_cmd" == *"--login-server https://"* ]]; then
  echo -e "${INFO}${YW}Forward TCP 443 + TCP 80 (certificate) + UDP 3478 (DERP) to this container.${CL}"
fi
