# home-server

Docker Compose files and scripts for my home server. Each service lives in
`docker/<service>/docker-compose.yml` and is managed with [Task](https://taskfile.dev).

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

4. Start everything:

   ```sh
   ./devops/start-all-services.sh
   ```

5. Optional: start the services at boot with systemd. The unit expects the repo at `/root/repos/home-server`.

   ```sh
   sudo cp devops/home-server-docker.service /etc/systemd/system/
   sudo systemctl enable home-server-docker.service
   ```

   At boot this runs `devops/start-services-on-startup.sh`, which starts everything and then stops the
   services listed in `services_to_stop` in that script.

## Everyday commands

Run `task` to list every task. The most used ones:

| Command | What it does |
|---|---|
| `task <service>-up`, `-down`, `-restart`, `-log`, `-status` | Manage one service, e.g. `task jellyfin-up` |
| `task <service>-update-and-restart` | Pull the latest image and restart one service |
| `task all-up`, `task all-down`, `task all-update-and-restart` | The same for every service |
| `task media-up`, `task iot-up`, `task finance-up`, ... | The same for a group (see the `*_SERVICES` lists in `Taskfile.yml`) |
| `task <service>-debug` | Open a shell inside a running container |

### Adding a service

1. Create `docker/<service>/docker-compose.yml`. Declare its volumes as `external: true`.
2. Add the service name to one of the `*_SERVICES` lists in `Taskfile.yml`.
3. Run `task generate`. It fails if a listed service has no compose file, and it regenerates
   `Taskfile.generated.yml`, which holds the per-service tasks used for tab completion.
4. Create its volumes with `task <volume>-create`.

## Networks

| Network | Used by |
|---|---|
| `docker-net` | Most services. Nginx Proxy Manager reaches them here by container name. |
| `docker-vpn-net` | gluetun, and Nginx Proxy Manager so it can reach the services behind the VPN |
| `bookstack-internal`, `nextcloud-network-internal`, `firefly_iii` | Each app and its own database only |
| `telegraf-docker-socket` | Telegraf and its read-only Docker socket proxy only |

Home Assistant and the Matter server use host networking, which Home Assistant needs for device discovery.

## Services behind the VPN

These services use `network_mode: "container:gluetun"`, so all of their traffic goes through the VPN and
their ports are published by the gluetun container:

`qbittorrent`, `radarr`, `sonarr`, `prowlarr`, `bazarr`, `jellyseerr`, `flaresolverr`, `speedtest-tracker-vpn`

They lose their network whenever gluetun is recreated or restarted, so restart them together:

```sh
./devops/restart-services-under-vpn.sh
```

The script waits until gluetun's healthcheck reports healthy (3 minutes at most, change it with
`GLUETUN_TIMEOUT_SECONDS`) before it starts the services.

## Backups

Backups are written to `./backups`, which git ignores.

| Command | What it does |
|---|---|
| `task backup-all-databases` | Dumps the Bookstack, Nextcloud and Firefly III MariaDB databases with `mariadb-dump`, and backs up InfluxDB with `influx backup`. Safe while the services run. |
| `task db-dump c=<container>` | Dumps one MariaDB container |
| `task influxdb-backup` | Backs up InfluxDB into the `influxdb-volume-db-backups` volume |
| `task backup-and-tar-all-volumes` | Copies every volume into `./backups` and compresses each one. Stop the services first, or database volumes may be copied mid-write. |

These backups stay on the server, so copy them somewhere else as well.
