# home-server

Docker Compose files and scripts for my home server, managed with [Task](https://taskfile.dev).

Each service lives in `docker/<folder>/docker-compose.yml`. The root `compose.yml` includes all of them
as a single compose project, `home-server`, so services in different folders can depend on each other.
Every service has `profiles`, which define the groups (`media`, `iot`, ...) and which services start at
boot (`autostart`). Because of that, a bare `docker compose up` starts nothing: use the tasks below, or
`docker compose --profile '*' <command> <service>`.

## Requirements

- Docker with the Compose plugin
- [go-task](https://taskfile.dev/installation/) (`task`)
- An Nvidia GPU and the Nvidia container toolkit, for Jellyfin hardware transcoding

## First-time setup

1. Copy every `*.env.example` to the same name without `.example`, and fill it in:
   - `.env` holds the shared settings (ports, paths, `TZ`, `PUID`/`PGID`) used by all compose files
   - `docker/fireflyiii/.env`, `.db.env` and `.importer.env`
   - `docker/grafana/grafana.env`
   - `docker/influxdb/influxdb.env` and `docker/influxdb/telegraf.env`
2. Pull the images, then create the shared networks and the volumes:

   ```sh
   task setup-repo
   ```

3. Create a Mosquitto user before starting Mosquitto, and use the same user in Zigbee2MQTT and Home Assistant:

   ```sh
   task mosquitto-passwd u=<user name>
   ```

4. Start the services:

   ```sh
   task boot      # the services with the autostart profile
   task all-up    # or everything
   ```

5. Optional: start the services at boot, and check every 2 minutes that the services behind the VPN still
   have a network (see below). The units expect the repo at `/root/repos/home-server`.

   ```sh
   sudo cp devops/home-server-docker.service devops/home-server-vpn-heal.service devops/home-server-vpn-heal.timer /etc/systemd/system/
   sudo systemctl daemon-reload
   sudo systemctl enable home-server-docker.service
   sudo systemctl enable --now home-server-vpn-heal.timer
   ```

   At boot this runs `task boot`, which stops the services without the `autostart` profile and starts
   those with it.

### Migrating from the per-folder layout

Before `compose.yml` existed, each folder was its own compose project. Those containers use the same
names, so remove them once before starting the new project (volumes are external and are kept):

```sh
task migrate-to-single-project
task boot
```

## Everyday commands

Run `task` to list every task. The most used ones:

| Command | What it does |
|---|---|
| `task <folder>-up`, `-down`, `-restart`, `-log`, `-status` | Manage the services of one folder, e.g. `task jellyfin-up` |
| `task <folder>-update-and-restart` | Pull the latest images and recreate one folder's services |
| `task <group>-up`, `task <group>-down`, ... | The same for a profile: `admin`, `media`, `torrent`, `vpn`, `services-under-vpn`, `finance`, `util`, `iot`, `other`, `autostart` |
| `task all-up`, `task all-down`, `task all-update-and-restart` | The same for every service |
| `task up c=<folder>`, `task up g=<group>` | The generic forms the tasks above call |
| `task boot` | Stop the services without the `autostart` profile and start those with it |
| `task <folder>-debug` | Open a shell inside a running container |

Starting a service also starts what it depends on: `task radarr-up` starts gluetun first if it is not
running, and waits until it is healthy.

### Adding a service

1. Create `docker/<folder>/docker-compose.yml`. Declare its volumes as `external: true`, and give every
   service a one-line `profiles: [<group>, autostart]` (leave out `autostart` if it should not start at boot).
2. Run `task generate`. It fails if a service has no profiles, and it regenerates `compose.yml` and
   `Taskfile.generated.yml` (the per-folder and per-group tasks used for tab completion).
3. Create its volumes with `task <volume>-create`.

## Networks

| Network | Used by |
|---|---|
| `docker-net` | Most services. Nginx Proxy Manager reaches them here by container name. |
| `docker-vpn-net` | gluetun, and Nginx Proxy Manager so it can reach the services behind the VPN |
| `bookstack-internal`, `nextcloud-network-internal`, `firefly_iii` | Each app and its own database only |
| `telegraf-docker-socket` | Telegraf and its read-only Docker socket proxy only |
| `ollama-internal` | Ollama and Open WebUI only. Ollama has no authentication, so nothing else can reach it |

Home Assistant and the Matter server use host networking, which Home Assistant needs for device discovery.

## Services behind the VPN

These services have the `services-under-vpn` profile and use `network_mode: "service:gluetun"`, so all of
their traffic goes through the VPN and their ports are published by the gluetun container:

`qbittorrent`, `radarr`, `sonarr`, `prowlarr`, `bazarr`, `jellyseerr`, `flaresolverr`, `speedtest-tracker-vpn`

They lose their network whenever gluetun is restarted or recreated. This is handled in two ways:

- They depend on gluetun with `condition: service_healthy` and `restart: true`. Compose starts them only
  once gluetun is healthy, and restarts them whenever it restarts gluetun itself.
- When Docker restarts gluetun on its own, for example after a crash, Compose is not involved.
  `devops/heal-services-under-vpn.sh` finds the services that are left without a network, and restarts or
  recreates them. It runs after every `task` up and restart, and every 2 minutes from
  `home-server-vpn-heal.timer`. Run it by hand with `task heal-services-under-vpn`.

## Backups

Backups are written to `./backups`, which git ignores.

| Command | What it does |
|---|---|
| `task backup-all-databases` | Dumps the Bookstack, Nextcloud and Firefly III MariaDB databases with `mariadb-dump`, and backs up InfluxDB with `influx backup`. Safe while the services run. |
| `task db-dump c=<container>` | Dumps one MariaDB container |
| `task influxdb-backup` | Backs up InfluxDB into the `influxdb-volume-db-backups` volume |
| `task backup-and-tar-all-volumes` | Copies every volume into `./backups` and compresses each one. Stop the services first, or database volumes may be copied mid-write. |

These backups stay on the server, so copy them somewhere else as well.
