# Deploying to Google Cloud (extra credit)

Target: one **Compute Engine** VM running the Flask app (gunicorn + nginx) and
the SQLite database on the VM's disk. About 15 minutes.

The live URL must work between **12/11/2026 11:59 pm and 12/23/2026 11:59 pm**.
Delete the VM after that (step 7).

---

## 1. Set up the project (once)

1. Redeem the coupon: https://console.cloud.google.com/education (or the link
   in the coupon email). This creates a billing account with the credit.
2. Console → project picker (top bar) → **New Project** → name `cs348-project` → Create.
   Make sure that project is selected.
3. Console → **Compute Engine** → click **Enable** for the Compute Engine API
   (takes ~1 minute).

## 2. Create the VM

Easiest: click **Activate Cloud Shell** (the `>_` icon, top right) and paste:

```bash
gcloud config set compute/zone us-central1-a

gcloud compute instances create cs348-app \
  --machine-type=e2-micro \
  --image-family=debian-12 --image-project=debian-cloud \
  --boot-disk-size=10GB --boot-disk-type=pd-standard \
  --tags=http-server

# Allow web traffic (port 80) to VMs tagged http-server.
# If it says "already exists", that's fine.
gcloud compute firewall-rules create allow-http \
  --allow=tcp:80 --target-tags=http-server
```

(Console alternative: Compute Engine → VM instances → **Create instance**;
region `us-central1`, machine type `e2-micro`, boot disk Debian 12 /
Standard persistent disk / 10 GB, and tick **Allow HTTP traffic**.)

## 3. Install the app on the VM

```bash
gcloud compute ssh cs348-app          # or click "SSH" next to the VM in the console
```

Inside the VM:

```bash
curl -fsSL https://raw.githubusercontent.com/tranlengocvo/cs348-project/main/deploy/setup.sh | sudo bash
```

The last line prints `Done. Open: http://<EXTERNAL-IP>`. Open it in your
browser. Put that URL in `STAGE3.md` and in your Brightspace submission.

## 4. Check it is working

```bash
sudo systemctl status cs348 --no-pager     # should say "active (running)"
curl -s localhost | head -5                # HTML from the app
sudo journalctl -u cs348 -n 50 --no-pager  # app logs if something is wrong
```

## 5. Update the live app after you push new code

SSH into the VM and run the same command again. It pulls the latest code and
restarts the app. **The data is kept** (it only creates the database if it is
missing).

```bash
curl -fsSL https://raw.githubusercontent.com/tranlengocvo/cs348-project/main/deploy/setup.sh | sudo bash
```

Reset the data to the sample data (e.g. right before recording):

```bash
sudo systemctl stop cs348
sudo rm /var/lib/cs348/assets.db
curl -fsSL https://raw.githubusercontent.com/tranlengocvo/cs348-project/main/deploy/setup.sh | sudo bash
```

## 6. Proving it runs in the cloud (for the demo)

- Console → Compute Engine → VM instances: show `cs348-app` and its
  **External IP**, and that it matches the URL in your browser.
- SSH into the VM and show the database file and its data:

```bash
sudo ls -l /var/lib/cs348/
sudo sqlite3 /var/lib/cs348/assets.db "SELECT asset_id, asset_name, price FROM asset ORDER BY asset_id DESC LIMIT 5;"
```

  Add an asset in the browser, re-run the query, and the new row appears.

**Do not stop the VM** until grading is over: a stopped/started VM gets a new
external IP and your submitted URL would break.

## 7. Delete everything after 12/23/2026

```bash
gcloud compute instances delete cs348-app --zone=us-central1-a
gcloud compute firewall-rules delete allow-http
```

Or delete the whole project: Console → IAM & Admin → Settings → **Shut down**.

---

### Security notes (FAQ #3)

- No database server and no database port: SQLite is a file on the VM.
- Only ports 80 (HTTP) and 22 (SSH, Google-key authenticated) are reachable.
- gunicorn listens on `127.0.0.1` only; nginx is the public entry point.
- The app runs as the unprivileged `cs348` user, with systemd allowing writes
  only to `/var/lib/cs348`.
- `SECRET_KEY` is random, generated on the VM, stored in `/etc/cs348.env`
  (root-only), and never committed to GitHub.
