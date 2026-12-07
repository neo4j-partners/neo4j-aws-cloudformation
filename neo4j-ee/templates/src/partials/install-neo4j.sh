verify_neo4j_installed() {
  # Neo4j and cypher-shell are baked into the AMI at a pinned version (AD-1).
  # The boot path installs no package, so a missing package fails closed.
  local cypherShell="${CYPHER_SHELL_PATH:-/usr/bin/cypher-shell}"
  echo "Verifying the baked Neo4j install..."
  if ! rpm -q neo4j-enterprise; then
    fail "neo4j-enterprise is not installed. The AMI must bake Neo4j."
  fi
  if [[ ! -x "${cypherShell}" ]]; then
    fail "${cypherShell} is missing. The AMI must bake cypher-shell."
  fi
  systemctl enable neo4j
}
configure_restart_policy() {
  # The packaged unit sets Restart=on-abnormal, which ignores a non-zero exit
  # code. -XX:+ExitOnOutOfMemoryError exits with code 3, so Neo4j would stay
  # down after a heap OOM. The ASG health check is EC2-only and never sees it.
  # on-failure restarts on any unclean exit. The start limit stops a node that
  # cannot start from looping forever. systemctl stop is never restarted.
  local dropInDir="${NEO4J_SYSTEMD_DROPIN_DIR:-/etc/systemd/system/neo4j.service.d}"
  echo "Configuring the Neo4j restart policy..."
  mkdir -p "${dropInDir}"
  printf '%s\n' \
    '[Unit]' \
    'StartLimitIntervalSec=300' \
    'StartLimitBurst=5' \
    '' \
    '[Service]' \
    'Restart=on-failure' \
    'RestartSec=10' \
    > "${dropInDir}/10-restart-policy.conf"
  systemctl daemon-reload
}
set_initial_password() {
  local initialPassword="$1"
  local argFile
  # neo4j-admin expands an @file argument, so the password is read from a
  # file and never appears in the process list. printf is a shell builtin,
  # so writing the file starts no process either. neo4j-admin parses the
  # file as shell-like tokens. The alphanumeric Password pattern is what
  # keeps the file safe to parse.
  argFile=$(umask 077 && mktemp)
  printf '%s\n' "${initialPassword}" > "${argFile}"
  # Admin commands run as the service user, so the auth file they write
  # has the right owner. The file is readable only by that user.
  if ! chown neo4j:neo4j "${argFile}" || ! chmod 0400 "${argFile}"; then
    rm -f "${argFile}"
    fail "Could not hand the initial password file to the neo4j user."
  fi
  if ! runuser -u neo4j -- neo4j-admin dbms set-initial-password "@${argFile}"; then
    rm -f "${argFile}"
    fail "neo4j-admin dbms set-initial-password failed."
  fi
  rm -f "${argFile}"
}
start_neo4j() {
  local initialPassword="$1"
  local isFirstBoot="$2"
  # The initial password must be set before the first start creates the
  # system database.
  if [[ "${isFirstBoot}" == "true" ]]; then
    set_initial_password "${initialPassword}"
  fi
  echo "Starting Neo4j..."
  service neo4j start
}
