FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        bash \
        ca-certificates \
        coreutils \
        openssh-client \
        openssh-server \
        rclone \
        tar \
        zstd \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --create-home --shell /bin/bash deployer \
    && echo 'deployer:e2e-only-password' | chpasswd \
    && mkdir -p /run/sshd

COPY sshd_config /etc/ssh/sshd_config.d/99-e2e.conf
COPY entrypoint.sh /entrypoint.sh
RUN chmod 0755 /entrypoint.sh

EXPOSE 2222
ENTRYPOINT ["/entrypoint.sh"]
