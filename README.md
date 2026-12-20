# samsung-tv-matter

A Matter bridge for Samsung Frame TVs, built to run under
[matter-manager](https://github.com/Crystal-Matter/matter-manager). It talks to each TV over the
local network with [`samsung_tv`](https://github.com/stakach/samsung_frame_tv_client), without
SmartThings or any cloud service.

## What a home app sees

Each TV is two devices on the bridge.

**A video player**, named after the TV. This is how Matter describes a TV: power, play, pause and
stop, and a keypad for the rest of the remote (arrows, select, back, home, menu, numbers,
channels, volume, mute, source, rewind and fast forward). Apple Home doesn't show Matter video
players yet. It's there for the home apps that do, and for Apple Home once it does.

**A group of switches**, named after the TV with "Controls" added, for home apps that only show
switches. A home app shows them together as one device.

| Switch | What it does |
|--------|--------------|
| Power | On and off. Follows the TV, so it's right when the remote is used. Off is standby, and takes about 4 seconds because the bridge holds the power key. |
| Mute | Each flip presses mute. The TV doesn't say whether it's muted, so the switch can be out of step after the remote is used. |
| Play | Presses play, then turns itself back off. |
| Pause | Presses pause, then turns itself back off. |
| Volume Up | One step up, then turns itself back off. |
| Volume Down | One step down, then turns itself back off. |
| Art Mode | Switches a Frame TV to art mode. From standby the TV is woken first, which can take tens of seconds, and the switch stays on until it's done. The TV doesn't say whether it's showing art, so pressing this while it is switches art mode off. |

Every switch carries its name as a Matter label and as a tag, and a number that tells it apart
from the others. Which of these a home app shows is up to the app.

Each switch also says where it sits on a remote, with tags from Matter's Common Position
namespace. matter-manager lays the controls out from them:

| | | |
|---|---|---|
| Power | | Art Mode |
| Volume Down | Mute | Volume Up |
| Play | | Pause |

Volume and mute also work when the TV plays through an amplifier over HDMI eARC.

The TV doesn't report what it's playing. The video player shows the last of play, pause or stop
that was asked for through the bridge.

## Install with matter-manager

1. In matter-manager, add a bridge from `Crystal-Matter/samsung_tv_matter`.
2. Fill in its settings: an ID, a name and the address of each TV. Give each TV a fixed address
   on your router.
3. Start the bridge and add it to your home.
4. Turn each TV on. It asks whether to allow "Matter Bridge". Choose **Allow**.

The bridge leaves a TV alone until it has been added to a home, so the prompt appears when
somebody is there to answer it. A TV in standby can't show the prompt, so the bridge waits for
it to be turned on. Until a TV has allowed the bridge, only its power state works.

## Configuration

`config.yaml`, see [`config.example.yaml`](config.example.yaml) and
[`config.schema.json`](config.schema.json):

```yaml
tv:
  - id: "living-room"
    name: "Frame TV"
    host: "192.0.2.20"
```

| Key | Required | |
|-----|----------|---|
| `id` | yes | Identifies the TV to home apps and names its pairing token. Never shown. Keep it when the TV is renamed or moved: a new ID is a new TV, which has to be allowed again. |
| `name` | yes | Shown in home apps, at most 23 bytes. |
| `host` | yes | The TV's IP address or host name. |
| `mac` | no | Wakes a TV that's fully off. Learned from the TV while it's on when left out, so it's only needed if the TV is off when the bridge starts. |
| `client_name` | no | What the TV calls the bridge. Default `Matter Bridge`. |
| `poll_interval` | no | Seconds between power state reads, 1 to 300. Default 5. |

The environment sets where things are kept:

| Variable | Default | |
|----------|---------|---|
| `SAMSUNG_TV_CONFIG_FILE` | `config.yaml` | The configuration |
| `MATTER_STORAGE_FILE` | `data/samsung-tv-matter.yml` | The bridge's Matter state |
| `SAMSUNG_TV_TOKEN_DIR` | beside the Matter state | Each TV's pairing token, `<id>.token` |
| `MATTER_PORT` | `5540` | The Matter UDP port |
| `LOG_LEVEL` | `info` | |

With Docker, the Matter state and the pairing tokens are in `./matter-data`. A token lets
anything on the network control the TV, so keep that directory private. matter-manager's backups
include it.

## Running without matter-manager

```shell
cp config.example.yaml config.yaml   # then edit it
docker compose up -d
docker compose logs | grep "pairing code"
```

`network_mode: host` is required for Matter. The container runs as `MATTER_UID:MATTER_GID`,
1000:1000 unless set, which has to be able to write `./matter-data`.

Or from source, with Crystal 1.22 or later:

```shell
shards build samsung-tv-matter
bin/samsung-tv-matter
```

## Upgrading from 0.1

0.1 was a single Matter device configured with `TV_IP` and other environment variables. 0.2 is
a bridge with a different layout, so:

1. Remove the old device from your home app.
2. Move the settings into `config.yaml`: `TV_IP` is `host`, `TV_MAC` is `mac` and `TV_NAME` is
   `client_name`.
3. To keep the TV from asking to allow the bridge again, copy the old `data/tv.token` to
   `matter-data/<id>.token` and keep the same `client_name`.
4. Start the bridge and add it to your home with its new pairing code. The old Matter storage
   file isn't used.

## Development

```shell
shards install
crystal spec
crystal tool format
shards build ameba && bin/ameba
```

The specs run against a stand-in for the TV, no hardware is needed.
`scripts/publish-image.sh` builds and pushes `stakach/samsung-tv-matter:latest` for amd64 and
arm64.

## Contributors

- [Stephen von Takach](https://github.com/stakach) - creator and maintainer
