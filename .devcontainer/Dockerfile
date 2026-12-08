FROM mcr.microsoft.com/devcontainers/base:trixie

ARG DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        gnupg \
        jq \
        less \
        openssh-client \
        pipx \
        podman \
        rsync \
        shellcheck \
        sshpass \
        unzip \
        yamllint \
    && rm -rf /var/lib/apt/lists/* \
    && install -d -m 0700 -o vscode -g vscode /home/vscode/.gnupg

RUN PIPX_HOME=/opt/pipx PIPX_BIN_DIR=/usr/local/bin pipx install ansible-core \
    && PIPX_HOME=/opt/pipx PIPX_BIN_DIR=/usr/local/bin pipx install ansible-lint \
    && PIPX_HOME=/opt/pipx PIPX_BIN_DIR=/usr/local/bin pipx install podman-compose
