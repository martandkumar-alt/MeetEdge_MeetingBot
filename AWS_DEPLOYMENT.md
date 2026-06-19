# MeetEdge — AWS Deployment Guide (24x7 Automated)

Full deployment of MeetEdge on AWS EC2. Once done, everything runs automatically:
- Celery Beat checks for upcoming meetings every 1 minute
- Bots join, record, transcribe, summarize — no manual action needed
- SSL auto-renews via Certbot
- All containers restart on crash or reboot

---

## Architecture on AWS

```
Internet
   │
   ▼
EC2 Instance (Elastic IP)
   │
   ├── Nginx (80/443) — reverse proxy + SSL
   ├── Next.js frontend (port 3000, internal)
   ├── FastAPI backend (port 8000, internal)
   ├── Celery Worker (background tasks)
   ├── Celery Beat (scheduler — bot join every 1min, calendar sync every 10min)
   ├── PostgreSQL (port 5432, internal)
   └── Redis (port 6379, internal)
```

All services run in Docker. Only ports 80, 443, 22 are exposed externally.

---

## Step 1: Launch EC2 Instance

### Recommended Specs
| Setting | Value |
|---|---|
| AMI | **Ubuntu 24.04 LTS** |
| Instance Type | **`t3.large`** (2 vCPU, 8 GB RAM) — minimum `t3.medium` (4 GB) |
| Storage | **30 GB gp3** (SSD) |
| Key Pair | Create new `.pem` key, download and keep safe |

### Security Group Rules
| Type | Port | Source |
|---|---|---|
| SSH | 22 | Your IP only (e.g. `YOUR_IP/32`) |
| HTTP | 80 | 0.0.0.0/0 |
| HTTPS | 443 | 0.0.0.0/0 |

### Steps
1. AWS Console → **EC2 → Launch Instance**
2. Name: `meetedge-prod`
3. AMI: Ubuntu Server 24.04 LTS
4. Instance type: `t3.large`
5. Key pair: Create new → download `.pem`
6. Network settings: Create security group with rules above
7. Storage: 30 GB gp3
8. **Launch instance**

---

## Step 2: Assign an Elastic IP

An Elastic IP ensures your server's IP never changes (important for DNS).

1. EC2 Console → **Elastic IPs → Allocate Elastic IP**
2. Click **Associate Elastic IP**
3. Select your `meetedge-prod` instance
4. Note the Elastic IP address (e.g. `13.234.56.78`)

---

## Step 3: Point Your Domain to AWS

Go to your domain registrar (or Route 53) and add:

| Record | Type | Value |
|---|---|---|
| `meetedge.yourdomain.com` | A | `<YOUR_ELASTIC_IP>` |
| `www.meetedge.yourdomain.com` | A | `<YOUR_ELASTIC_IP>` |

DNS propagates in 5–30 minutes. You can check with:
```bash
nslookup meetedge.yourdomain.com
```

---

## Step 4: SSH Into the Server

```bash
chmod 400 your-key.pem
ssh -i your-key.pem ubuntu@<YOUR_ELASTIC_IP>
```

---

## Step 5: Install Docker & Dependencies

Run these commands on the EC2 instance:

```bash
# Update system
sudo apt update && sudo apt upgrade -y

# Install Docker
curl -fsSL https://get.docker.com | sudo bash

# Add ubuntu user to docker group (no sudo needed for docker)
sudo usermod -aG docker ubuntu
newgrp docker

# Verify Docker works
docker --version
docker compose version

# Install git and other utilities
sudo apt install -y git nano htop
```

---

## Step 6: Clone MeetEdge on the Server

```bash
# Clone your repository
git clone https://github.com/YOUR_USERNAME/meetedge.git /home/ubuntu/meetedge
cd /home/ubuntu/meetedge
```

**OR if not on GitHub**, copy files from your Mac using SCP:

```bash
# Run this from your LOCAL Mac terminal (not the server)
scp -i your-key.pem -r /Users/martandsingh/Documents/MeetEdge/ ubuntu@<YOUR_ELASTIC_IP>:/home/ubuntu/meetedge/
```

---

## Step 7: Set Up Environment Variables

On the server, create `.env.prod` in the project root:

```bash
cd /home/ubuntu/meetedge
cp .env.prod.example .env.prod   # if example exists
nano .env.prod
```

Fill in all values — here's what MeetEdge needs:

```env
# Database
POSTGRES_USER=meetedge
POSTGRES_PASSWORD=STRONG_PASSWORD_HERE
POSTGRES_DB=meetedge
DATABASE_URL=postgresql+asyncpg://meetedge:STRONG_PASSWORD_HERE@postgres:5432/meetedge

# Redis
REDIS_PASSWORD=STRONG_REDIS_PASSWORD_HERE
REDIS_URL=redis://:STRONG_REDIS_PASSWORD_HERE@redis:6379/0

# App
SECRET_KEY=GENERATE_WITH: python3 -c "import secrets; print(secrets.token_hex(32))"
APP_DOMAIN=meetedge.yourdomain.com
NEXT_PUBLIC_API_URL=https://meetedge.yourdomain.com

# CORS
EXTRA_CORS_ORIGINS=https://meetedge.yourdomain.com,https://www.meetedge.yourdomain.com

# Recall.ai
RECALL_API_KEY=your_recall_api_key
RECALL_API_REGION=us-east-1   # or us-west-2, eu-central-1

# Recall.ai webhook — MUST point to your live domain
RECALL_WEBHOOK_URL=https://meetedge.yourdomain.com/api/v1/bot/webhook

# LLM
OPENAI_API_KEY=sk-...
# OR
GROQ_API_KEY=gsk_...

# Email (for notifications)
SMTP_HOST=smtp.gmail.com
SMTP_PORT=587
SMTP_USER=your@gmail.com
SMTP_PASSWORD=your_app_password

# Google OAuth (for calendar sync)
GOOGLE_CLIENT_ID=your_google_client_id
GOOGLE_CLIENT_SECRET=your_google_client_secret
GOOGLE_REDIRECT_URI=https://meetedge.yourdomain.com/api/v1/auth/google/callback
```

Save with `Ctrl+O`, exit with `Ctrl+X`.

---

## Step 8: Copy Google Credentials

MeetEdge uses `credentials.json` and `token.json` for Google Calendar access. Copy them to the server:

```bash
# From your LOCAL Mac terminal:
scp -i your-key.pem /Users/martandsingh/Documents/MeetEdge/backend/credentials.json \
    ubuntu@<YOUR_ELASTIC_IP>:/home/ubuntu/meetedge/backend/google_credentials/

scp -i your-key.pem /Users/martandsingh/Documents/MeetEdge/backend/token.json \
    ubuntu@<YOUR_ELASTIC_IP>:/home/ubuntu/meetedge/backend/google_credentials/
```

---

## Step 9: Update Nginx Config for Your Domain

On the server, edit nginx config to replace placeholder domain with your real domain:

```bash
sed -i 's/your-domain.com/meetedge.yourdomain.com/g' /home/ubuntu/meetedge/nginx/nginx.conf
```

---

## Step 10: Get SSL Certificate (First Time)

Run Nginx on HTTP only first so Certbot can verify domain ownership:

```bash
cd /home/ubuntu/meetedge

# Start only Nginx temporarily (HTTP mode)
docker compose -f docker-compose.prod.yml up -d nginx

# Get certificate
docker run --rm \
  -v $(pwd)/nginx/certs:/etc/letsencrypt \
  -v certbot_webroot:/var/www/certbot \
  -p 80:80 \
  certbot/certbot certonly \
  --standalone \
  -d meetedge.yourdomain.com \
  -d www.meetedge.yourdomain.com \
  --email your@email.com \
  --agree-tos \
  --non-interactive

# Stop temp nginx
docker compose -f docker-compose.prod.yml down
```

> **Important:** Domain DNS must be pointing to your Elastic IP before this step. Certbot verifies domain ownership via HTTP.

---

## Step 11: Build and Start Everything

```bash
cd /home/ubuntu/meetedge

# Build all images (takes 5-10 minutes first time)
docker compose -f docker-compose.prod.yml build

# Start all services in background
docker compose -f docker-compose.prod.yml up -d

# Watch logs to confirm everything started
docker compose -f docker-compose.prod.yml logs -f
```

### Verify All Services Are Running
```bash
docker compose -f docker-compose.prod.yml ps
```

Expected output — all should show `Up` or `healthy`:
```
meetedge-postgres       Up (healthy)
meetedge-redis          Up (healthy)
meetedge-backend        Up (healthy)
meetedge-celery-worker  Up
meetedge-celery-beat    Up
meetedge-frontend       Up
meetedge-nginx          Up
meetedge-certbot        Up
```

---

## Step 12: Auto-Start on Server Reboot

All containers already have `restart: always` in `docker-compose.prod.yml`. But Docker itself needs to start on boot:

```bash
sudo systemctl enable docker
sudo systemctl start docker
```

Now create a systemd service so docker-compose starts automatically:

```bash
sudo nano /etc/systemd/system/meetedge.service
```

Paste:

```ini
[Unit]
Description=MeetEdge Docker Compose
Requires=docker.service
After=docker.service network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
WorkingDirectory=/home/ubuntu/meetedge
ExecStart=/usr/bin/docker compose -f docker-compose.prod.yml up -d
ExecStop=/usr/bin/docker compose -f docker-compose.prod.yml down
TimeoutStartSec=300
User=ubuntu
Group=ubuntu

[Install]
WantedBy=multi-user.target
```

Enable it:

```bash
sudo systemctl daemon-reload
sudo systemctl enable meetedge
```

Now MeetEdge starts automatically on every boot — no human needed.

---

## Step 13: Register Recall.ai Webhook

After deployment, register your webhook URL with Recall.ai so it can send transcripts back:

1. Log in to [recall.ai](https://recall.ai) dashboard
2. Go to **Webhooks → Add Webhook**
3. URL: `https://meetedge.yourdomain.com/api/v1/bot/webhook`
4. Events: Select all (bot status changes, transcript updates, etc.)
5. Save

OR set `RECALL_WEBHOOK_URL` in `.env.prod` — MeetEdge registers it automatically on startup.

---

## What Runs Automatically (24x7)

Once deployed, this all happens with zero human input:

| Every | What Happens |
|---|---|
| 1 minute | Celery Beat checks for meetings starting ≤2 min from now |
| On meeting found | Creates Recall.ai bot → bot joins Google Meet |
| During meeting | Bot records + live transcription |
| Meeting ends | Webhook fires → transcript fetched → LLM summarizes → action items extracted |
| After meeting | Email notification sent with summary |
| 10 minutes | Google Calendar re-synced for all users |
| 12 hours | SSL certificate renewal attempted (auto, via Certbot) |
| On any crash | Docker auto-restarts the crashed container |
| On server reboot | systemd auto-starts all containers |

---

## Useful Commands

```bash
# View all container status
docker compose -f docker-compose.prod.yml ps

# View live logs (all services)
docker compose -f docker-compose.prod.yml logs -f

# View logs for specific service
docker compose -f docker-compose.prod.yml logs -f celery-beat
docker compose -f docker-compose.prod.yml logs -f backend

# Restart a specific service
docker compose -f docker-compose.prod.yml restart celery-worker

# Restart everything
docker compose -f docker-compose.prod.yml restart

# Stop everything
docker compose -f docker-compose.prod.yml down

# Pull latest code and redeploy
git pull
docker compose -f docker-compose.prod.yml build
docker compose -f docker-compose.prod.yml up -d

# Check disk usage
df -h
docker system df
```

---

## Monitoring (Optional but Recommended)

### AWS CloudWatch — Get Alerted if Instance Goes Down
1. EC2 Console → select `meetedge-prod` → **Actions → Monitor → Manage CloudWatch alarms**
2. Create alarm: `StatusCheckFailed` metric
3. Action: Send email via SNS when alarm triggers
4. Cost: Free tier covers basic monitoring

### Free Uptime Monitor (UptimeRobot)
1. Sign up at [uptimerobot.com](https://uptimerobot.com) (free)
2. Add monitor: `https://meetedge.yourdomain.com/api/v1/health`
3. Alert via email/Telegram when down
4. Pings every 5 minutes

---

## Cost Estimate

| Resource | Monthly Cost |
|---|---|
| EC2 t3.large (24x7) | ~$60 |
| EC2 t3.medium (24x7) | ~$30 |
| Elastic IP (attached) | Free |
| EBS 30 GB gp3 | ~$2.40 |
| Data transfer | ~$1–5 |
| **Total** | **~$35–70/month** |

**To reduce cost:** Use `t3.medium` if meetings are infrequent. Or use a **Reserved Instance** (1-year commitment) — saves ~40%, bringing `t3.large` to ~$36/month.

---

## Troubleshooting

### Containers not starting
```bash
docker compose -f docker-compose.prod.yml logs postgres
docker compose -f docker-compose.prod.yml logs backend
```

### SSL certificate failed
- Ensure DNS is pointing to your Elastic IP (check with `nslookup`)
- Ensure port 80 is open in security group
- Re-run the certbot command from Step 10

### Celery beat not joining meetings
```bash
docker compose -f docker-compose.prod.yml logs celery-beat
docker compose -f docker-compose.prod.yml logs celery-worker
```
Check that `RECALL_API_KEY` and `RECALL_WEBHOOK_URL` are set correctly in `.env.prod`.

### Backend 500 errors
```bash
docker compose -f docker-compose.prod.yml logs backend
```
Usually means a missing env variable or DB migration issue.

### Run DB migrations manually
```bash
docker compose -f docker-compose.prod.yml exec backend alembic upgrade head
```

### Out of disk space
```bash
docker system prune -f   # remove unused images/containers
```
