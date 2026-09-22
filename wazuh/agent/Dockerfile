# Wazuh agent for the lab: Docker events (through the read-only proxy in
# wazuh/docker-events/) and integrity monitoring of the lab's configuration.
# Built here because Wazuh publishes no agent image for 4.9.0.
# Build context is the repository root (see wazuh/single-node/docker-compose.yml).
# Pinned by digest, so a rebuild is the same image; scripts/ci.ps1 -Stage images says when to move it.
FROM debian:12-slim@sha256:3783cc01769c7b2b1b83a5c5ad96c815348e28ed7da68e2e3687004faa906251
ARG WAZUH_VERSION=4.9.0-1
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl gnupg procps \
       python3 python3-docker \
    && curl -fsSL https://packages.wazuh.com/key/GPG-KEY-WAZUH \
       | gpg --dearmor -o /usr/share/keyrings/wazuh.gpg \
    && echo "deb [signed-by=/usr/share/keyrings/wazuh.gpg] https://packages.wazuh.com/4.x/apt/ stable main" \
       > /etc/apt/sources.list.d/wazuh.list \
    && apt-get update \
    && apt-get install -y --no-install-recommends "wazuh-agent=${WAZUH_VERSION}" \
    && apt-get purge -y curl gnupg && apt-get autoremove -y \
    && rm -rf /var/lib/apt/lists/*
# Wazuh's docker-listener parses each read as one event and dies on a burst;
# see the script for what it changes and why
COPY wazuh/agent/patch_docker_listener.py /tmp/patch_docker_listener.py
RUN python3 /tmp/patch_docker_listener.py /var/ossec/wodles/docker/DockerListener \
    && rm /tmp/patch_docker_listener.py
COPY wazuh/agent/ossec.conf /var/ossec/etc/ossec.conf
COPY wazuh/agent/entrypoint.sh /entrypoint.sh
RUN chown root:wazuh /var/ossec/etc/ossec.conf && chmod 640 /var/ossec/etc/ossec.conf \
    && chmod 755 /entrypoint.sh
ENTRYPOINT ["/entrypoint.sh"]
