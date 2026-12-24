# WireAdGuard

WireAdGuard runs an IPv4 WireGuard gateway, AdGuard Home and a recursive Unbound resolver on one Linux host. The only port intended for the public network is the WireGuard UDP port.

| Service | Address | Access |
| --- | --- | --- |
| WireGuard (`stargate`) | Host UDP 51820 by default | Each device gets its own profile |
| AdGuard Home DNS (`blackhole`) | `10.13.37.10:53` TCP and UDP | VPN clients and the container network |
| AdGuard Home administration | `127.0.0.1:3000` on the host | Use a local browser or SSH forwarding |
| Unbound (`theoracle`) | `10.13.37.20:5335` TCP and UDP | AdGuard and resolver loopback only |

## How traffic flows

```mermaid
flowchart LR
    Client -->|Encrypted tunnel| WG[WireGuard]
    WG -->|DNS| AG[AdGuard Home]
    AG -->|Allowed queries| UB[Unbound]
    UB -->|Recursive DNS| NS[Authoritative servers]
    WG -->|Other public IPv4 traffic| Internet
```

[The firewall](wireguard/firewall.nft) loads in the WireGuard container before any tunnel starts. If loading fails, WireGuard stays down. Peers can query AdGuard over TCP and UDP port 53. The firewall blocks access through the tunnel to the admin UI, Unbound, other peers, private networks and other destinations on TCP or UDP ports 53 and 853. Only use the container network for trusted services. The host and other containers on that network can still reach the admin UI.

The profiles request both default routes. **Only IPv4 is forwarded.** IPv6 sent through the VPN is dropped. This avoids providing a separate IPv6 exit. Devices with split tunneling, local routes or VPN exclusions can still send traffic outside the tunnel. Use always-on VPN with a kill switch on each device if traffic must stop when the tunnel disconnects.

### Privacy limits

- WireGuard encrypts traffic between the client and the gateway. Use HTTPS for the onward connection. The gateway and its provider can observe destination addresses.
- Unbound validates signed DNS records using a persistent DNSSEC trust anchor. Its recursive queries normally travel in cleartext. Query name minimisation reduces what individual DNS servers learn. [RFC 9076](https://www.rfc-editor.org/rfc/rfc9076.html) describes what DNS observers can see.
- DNS filtering applies to queries handled by AdGuard. DNS over HTTPS, custom ports and other tunnels can bypass it. Disable alternate secure DNS in managed browsers and devices or point them at a managed resolver. Review AdGuard query log and statistics retention before connecting clients.
- Keep the server clock synchronized for DNSSEC. Unbound needs outbound TCP and UDP port 53 to authoritative servers.

## Upgrading an existing installation

1. Back up the private configuration directories and volumes securely. Keep your existing `.env`. If you previously ran the stack as root, stop that instance and migrate the named volumes and bind-mounted files to your regular account before starting the rootless stack. Rootful and rootless engines have separate storage.
2. Follow the host preparation steps below, then [update the images](#updating-images) and recreate the containers.
3. **Change AdGuard's upstream and private reverse DNS addresses to `10.13.37.20:5335`.** Remove public fallbacks. See the AdGuard setup below.
4. Re-import the regenerated WireGuard profiles on every device. Check that each has `AllowedIPs = 0.0.0.0/0,::/0` and `DNS = 10.13.37.10`. If you maintain custom templates in `wireguard/conf/templates/`, check them before deployment.
5. The updated stack disables [profile QR codes in logs](https://docs.linuxserver.io/images/docker-wireguard/). Regeneration reuses keys. If old logs or profiles were disclosed, revoke the affected peers, generate fresh keys and re-enrol those devices.

## Deployment

### Prerequisites

Run the stack from your regular Linux account using [rootless Podman](https://github.com/containers/podman/blob/main/docs/tutorials/rootless_tutorial.md) with `podman-compose` or [rootless Docker](https://docs.docker.com/engine/security/rootless/) with Docker Compose. Keep using the same account for setup, updates and logs.

The host needs working user namespaces, subordinate UID and GID ranges, and kernel support for WireGuard and nftables. An administrator may need to install packages, enable these features or open the chosen UDP port once. The container cannot load host kernel modules. Check that `10.13.37.0/24` and `10.42.42.0/24` do not overlap your existing networks.

For Debian or Ubuntu, the Podman setup uses `podman`, `podman-compose`, `uidmap`, `passt` or `slirp4netns`, `git`, `make`, `wget` and `dns-root-data`. Use the default host ports 3000 and 51820 or choose a WireGuard port your account can publish.

### Step 1. Initial configuration

For a new installation, clone the repository and create your local environment file.

```bash
git clone https://github.com/opensecurity/wireadguard.git
cd wireadguard
install -m 600 .env-example .env
```

Keep the example `C_PUID` and `C_PGID` unless you have a custom user mapping.
They control file ownership inside the WireGuard container. Rootless engines
can map those IDs to different IDs on the host. Step 4 covers profile access.
Set `C_WIREGUARD_HOST` to the public IP address or DNS name clients will use
(without a scheme or port), or leave `auto` for public IP detection. Set
`C_TZ`, `C_WIREGUARD_PEERS` and `C_WIREGUARD_PORT` as needed. Allow the chosen
UDP port (default 51820) through the firewall and forward it to the same port
on this host if it is behind a router.

### Step 2. Prepare and deploy

WireGuard uses `NET_ADMIN` inside the container's network namespace to configure
the tunnel and firewall. The Makefile uses the system's root hints when
available and downloads them from InterNIC otherwise.

```bash
mkdir -p -m 700 adguard/conf wireguard/conf
make get-root-hints
```

#### Podman

Check that the first command prints `true` before starting the stack.

```bash
podman info --format '{{.Host.Security.Rootless}}'
podman-compose config
podman-compose up -d
podman-compose ps
podman exec theoracle unbound-checkconf /usr/local/unbound/unbound.conf
podman exec stargate wg show
```

#### Docker

Check that the selected Docker engine lists `name=rootless` in its security options. Membership in the `docker` group alone can give access to a rootful daemon.

```bash
docker info --format '{{json .SecurityOptions}}'
make up
```

Both launch methods generate WireGuard client profiles under `./wireguard/conf/`.

### Step 3. Configure AdGuard Home

1. Open [AdGuard Home](http://127.0.0.1:3000) on the host. For a remote server, run `ssh -N -L 3000:127.0.0.1:3000 user@server` on your workstation and open the same URL there.
2. In the wizard, listen on all interfaces inside the container. Keep the web interface on port **3000** and DNS on **53**. Create a strong, unique admin password.
3. Under **Settings → DNS settings**, set both **Upstream DNS servers** and **Private reverse DNS servers** to `10.13.37.20:5335` only. Remove public fallback resolvers. If you use bootstrap DNS for named upstreams, direct it to the same address.
4. Test the upstream, apply the settings and enable the desired filters. Do this before distributing profiles. DNS ports stay unpublished on the host.

### Step 4. Connect devices

Transfer a separate profile securely to each device. Numbered profiles start at `wireguard/conf/peer1/peer1.conf`. The configuration files and QR images contain private keys. Keep them out of source control, chat and shared logs.

If your account cannot read a mapped profile directly, export it into a private directory on the host. For Docker, replace `podman exec` with `docker exec`.

```bash
profile_dir=$(mktemp -d "$HOME/wireguard.XXXXXXXX") &&
  podman exec stargate cat /config/peer1/peer1.conf > "$profile_dir/peer1.conf" &&
  printf 'Profile saved to %s/peer1.conf\n' "$profile_dir"
```

After connecting, check each device.

- Run `nslookup example.org 10.13.37.10` and confirm the request in AdGuard's query log. Also verify that ordinary DNS requests from the device appear there.
- Confirm that the public IPv4 address is the VPN server's exit address. On an IPv6-capable network, verify that public IPv6 connections fail while the tunnel is active. If IPv6 still works outside the VPN, enable the platform's leak protection or block IPv6 locally.
- Confirm that the AdGuard admin page at `http://10.13.37.10:3000` is unreachable over the VPN. The host's loopback URL should still work.

## Operations

| Action | Rootless Docker | Rootless Podman |
| --- | --- | --- |
| Apply configuration changes | `make up` | `podman-compose up -d` |
| Follow logs | `make logs` | `podman-compose logs -f` |
| Restart existing containers | `make restart` | `podman-compose restart` |
| Stop and retain volumes | `make down` | `podman-compose down` |

Compose starts the resolver as `_unbound` with all capabilities dropped. Keep that user setting in place. The resolver configuration skips a second user switch. Keep the `unbound_iana` volume writable by `_unbound` so it can update the DNSSEC trust anchor.

If you change only the firewall file, recreate `stargate` with `docker compose up -d --force-recreate stargate` or the corresponding Podman command to reload the bind mount. Never load the container firewall directly on the host.

### Updating images

All three services use `:latest`. Pulling downloads the current images. Run `up` afterwards to apply them. Restarting an existing container keeps its original image. Updating the gateway may briefly interrupt VPN connections.

For Docker, run `make update` or the equivalent commands below.

```bash
docker compose pull && docker compose up -d
```

For Podman, run the following from the account that started the stack.

```bash
podman-compose pull && podman-compose up -d --force-recreate
```

These commands retain named volumes and bind-mounted configuration.

### Offline checks

Validate the Compose file with `docker compose --env-file .env-example config -q` or `podman-compose --env-file .env-example config -q` before deployment.
