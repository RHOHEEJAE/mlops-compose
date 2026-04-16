#!/bin/bash
set -euo pipefail
exec > /var/log/user-data.log 2>&1

echo "[$(date '+%Y-%m-%d %H:%M:%S')] ⑦ mlops-gitlab user-data 시작"

# ── 패키지 설치 ────────────────────────────────────────────────────────────────
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y docker.io awscli curl

mkdir -p /usr/local/lib/docker/cli-plugins
curl -fsSL "https://github.com/docker/compose/releases/download/v2.24.5/docker-compose-linux-x86_64" \
  -o /usr/local/lib/docker/cli-plugins/docker-compose
chmod +x /usr/local/lib/docker/cli-plugins/docker-compose

systemctl enable docker
systemctl start docker

# ── EBS 볼륨 마운트 (/dev/xvdf → /srv/gitlab) ─────────────────────────────────
echo "[$(date '+%Y-%m-%d %H:%M:%S')] EBS 볼륨 대기 중..."
for i in {1..30}; do
  [ -e /dev/xvdf ] && break
  sleep 3
done

if ! blkid /dev/xvdf | grep -q ext4; then
  mkfs.ext4 /dev/xvdf
fi
mkdir -p /srv/gitlab
echo "/dev/xvdf /srv/gitlab ext4 defaults,nofail 0 2" >> /etc/fstab
mount -a
mkdir -p /srv/gitlab/config /srv/gitlab/logs /srv/gitlab/data

# ── 퍼블릭 IP 취득 (GitLab external_url 설정용) ──────────────────────────────
GITLAB_IP=$(curl -s http://169.254.169.254/latest/meta-data/public-ipv4 || echo "localhost")
echo "[$(date '+%Y-%m-%d %H:%M:%S')] GitLab 퍼블릭 IP: $GITLAB_IP"

# ── docker-compose.yml 생성 ───────────────────────────────────────────────────
mkdir -p /opt/mlops

cat > /opt/mlops/docker-compose.yml << COMPOSE
version: '3.8'

services:

  # ─── GitLab CE ───────────────────────────────────────────────────────────────
  gitlab:
    image: gitlab/gitlab-ce:latest
    container_name: mlops-gitlab
    hostname: $GITLAB_IP
    environment:
      GITLAB_OMNIBUS_CONFIG: |
        external_url 'http://$GITLAB_IP'
        gitlab_rails['gitlab_shell_ssh_port'] = 2222
        registry_external_url 'http://$GITLAB_IP:5050'
        gitlab_rails['initial_root_password'] = 'mlopsAdmin2024!'
        gitlab_rails['initial_shared_runners_registration_token'] = 'mlops-runner-token'
    volumes:
      - /srv/gitlab/config:/etc/gitlab
      - /srv/gitlab/logs:/var/log/gitlab
      - /srv/gitlab/data:/var/opt/gitlab
    ports:
      - "80:80"
      - "443:443"
      - "2222:22"
      - "5050:5050"
    shm_size: '256m'
    restart: unless-stopped

  # ─── GitLab Runner ───────────────────────────────────────────────────────────
  # GitLab 기동 후 수동 등록 필요:
  #   docker exec -it mlops-gitlab-runner gitlab-runner register
  gitlab-runner:
    image: gitlab/gitlab-runner:latest
    container_name: mlops-gitlab-runner
    volumes:
      - /srv/gitlab-runner/config:/etc/gitlab-runner
      - /var/run/docker.sock:/var/run/docker.sock
    restart: unless-stopped
COMPOSE

cd /opt/mlops
docker compose up -d

echo "[$(date '+%Y-%m-%d %H:%M:%S')] ⑦ mlops-gitlab user-data 완료"
echo "GitLab 초기화에 약 5~10분 소요됩니다. 'docker logs -f mlops-gitlab' 으로 확인하세요."
