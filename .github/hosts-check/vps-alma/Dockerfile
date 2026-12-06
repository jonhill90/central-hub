# A stand-in AlmaLinux 10 VPS for CI's rehearsal of role vps_app_host (tests/test_vps_alma_rollback.sh,
# docs/specs/0016-vps-ci-rehearsals-and-starter-hub-checks.md): systemd as PID 1, sshd for Ansible, logind and D-Bus for
# the app users' linger, and a stand-in `tailscale` that answers `ip -4` with the test's tailnet address. Everything the
# role installs (Podman, Valkey, Docker Engine and Compose) it installs itself, from the same repositories as on the VPS.
# AlmaLinux's own init image, 10.3 (2026-11-16), pinned by digest.
FROM docker.io/almalinux/10-init:10.3@sha256:23e971919940bec58a6bd560691f1368ce103ecfb4776386acd5af0c3ad2a549
# sudo: the playbook runs with become, as on the VPS. The init image masks systemd-logind (a link to /dev/null), so
# `loginctl enable-linger` finds no org.freedesktop.login1 to activate; unmasked, the systemd package's own
# multi-user.target.wants link starts it at boot, as on the VPS. systemd-pam: the init image leaves it out, and with
# no systemd-user PAM file user@<uid>.service fails, so linger starts no user systemd and `systemctl --user` finds no bus.
RUN dnf -y install openssh-server python3 sudo dbus-broker systemd-pam iproute iptables-nft procps-ng shadow-utils util-linux \
 && dnf clean all \
 && systemctl unmask systemd-logind.service \
 && systemctl enable sshd dbus-broker \
 && mkdir -p /root/.ssh && chmod 700 /root/.ssh
# The user managers' PAM stack, for this container only: the image's own fails pam_unix's account check for the
# role's users, so user@<uid>.service exits 224/PAM (systemd-user.pam says why). The role changes no PAM file.
COPY systemd-user.pam /etc/pam.d/systemd-user
COPY tailscale-standin.sh /usr/local/bin/tailscale
COPY tailnet-standin.service /etc/systemd/system/tailnet-standin.service
RUN chmod 0644 /etc/pam.d/systemd-user && chmod 0755 /usr/local/bin/tailscale && systemctl enable tailnet-standin.service
