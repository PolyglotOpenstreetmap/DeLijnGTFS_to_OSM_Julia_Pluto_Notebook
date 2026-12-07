# De Lijn GTFS to OSM

Interactive Pluto notebook (`GTFS_to_OSM.jl`) served via `PlutoSliderServer.jl` to inspect De Lijn GTFS route variants, schedules (`opening_hours`), stop sequences against OpenStreetMap relations, and export `.osm` + `.gpx` files for JOSM.

## Deploying on Oracle Cloud Always Free

The `Dockerfile` uses `julia:1.10`, which natively supports both **ARM64 (`VM.Standard.A1.Flex`, up to 4 OCPU / 24 GB RAM Always Free)** and **x86_64**.

### 1. Create the VM
1. In Oracle Cloud Console, create an Ubuntu 22.04/24.04 instance with shape **`VM.Standard.A1.Flex`** (e.g. 2 OCPU, 12 GB RAM — well within Always Free).
2. In your VCN **Subnet → Security List → Ingress Rules**, add a TCP ingress rule for destination port **`7860`** (source `0.0.0.0/0`), or port **`80`/`443`** if using a reverse proxy like Caddy.

### 2. Install Docker & open the OS firewall
```bash
sudo apt-get update && sudo apt-get install -y docker.io docker-compose-v2
sudo usermod -aG docker $USER
# Re-login (or run `newgrp docker`)

# Oracle Ubuntu images block non-SSH ports in iptables by default:
sudo iptables -I INPUT 6 -m state --state NEW -p tcp --dport 7860 -j ACCEPT
sudo netfilter-persistent save
```

### 3. Copy files and data
Copy this directory to the VM (e.g. `~/delijn`) and place your GTFS Parquet folder (and optional `export.osm` or `export.parquet`) under `~/delijn/data/`:

```text
~/delijn/
├── Dockerfile
├── docker-compose.yml
├── GTFS_to_OSM.jl
├── DelijnRoutes.jl
├── DelijnMatching.jl
├── DelijnOverpass.jl
├── DelijnSchedules.jl
├── DelijnStopTable.jl
└── data/
    ├── gtfs_parquet/
    └── export.osm        # optional (or export.parquet)
```

### 4. Build and start
```bash
cd ~/delijn
docker compose up -d --build
docker compose logs -f
```

Once started, open `http://<your-vm-public-ip>:7860/` in your browser. To refresh the GTFS feed or `export.osm` later, replace the files in `~/delijn/data/` and run `docker compose restart` (no image rebuild needed).
