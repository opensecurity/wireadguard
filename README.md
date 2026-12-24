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

1. Back up the private configuration directories and volumes securely. Keep your existing `.env`. Stop client traffic during the switch.
2. Follow the host preparation steps below, then [update the images](#updating-images) and recreate the containers.
3. **Change AdGuard's upstream and private reverse DNS addresses to `10.13.37.20:5335`.** Remove public fallbacks. See the AdGuard setup below.
4. Re-import the regenerated WireGuard profiles on every device. Check that each has `AllowedIPs = 0.0.0.0/0,::/0` and `DNS = 10.13.37.10`. If you maintain custom templates in `wireguard/conf/templates/`, check them before deployment.
5. The updated stack disables [profile QR codes in logs](https://docs.linuxserver.io/images/docker-wireguard/). Regeneration reuses keys. If old logs or profiles were disclosed, revoke the affected peers, generate fresh keys and re-enrol those devices.

## Deployment

### Prerequisites

Use a Linux host with WireGuard and nftables support and sudo access. The examples below use
rootful Podman with `podman-compose` or Docker with Docker Compose. Check that
`10.13.37.0/24` and `10.42.42.0/24` do not overlap your existing networks.

On Debian or Ubuntu, install the Podman dependencies with

```bash
sudo apt-get update
sudo apt-get install -y podman podman-compose git make wget kmod dns-root-data
```

### Step 1. Initial configuration

For a new installation, clone the repository and create your local environment file.

```bash
git clone https://github.com/opensecurity/wireadguard.git
cd wireadguard
install -m 600 .env-example .env
```

Set `C_PUID` and `C_PGID` in `.env` to the output of `id -u` and `id -g`.
Set `C_WIREGUARD_HOST` to the public IP address or DNS name clients will use
(without a scheme or port), or leave `auto` for public IP detection. Set
`C_TZ`, `C_WIREGUARD_PEERS` and `C_WIREGUARD_PORT` as needed. Allow the chosen
UDP port (default 51820) through the firewall and forward it to the same port
on this host if it is behind a router.

### Step 2. Prepare and deploy

Load the required modules on the host if they are modular. The container uses
`NET_ADMIN` to configure the tunnel. Unbound uses the system's root hints
when available and downloads them from InterNIC otherwise.

```bash
sudo modprobe -a wireguard nf_tables nft_ct nft_chain_nat nft_masq
mkdir -p -m 700 adguard/conf wireguard/conf
make get-root-hints
```

#### Podman

Run the same Compose file with the [podman-compose provider](https://github.com/containers/podman-compose).
Use `sudo` consistently so each command sees the same containers and volumes.

```bash
sudo podman-compose config
sudo podman-compose up -d
sudo podman-compose ps
sudo podman exec theoracle unbound-checkconf /usr/local/unbound/unbound.conf
sudo podman exec stargate wg show
```

#### Docker

```bash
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

After connecting, check each device.

- Run `nslookup example.org 10.13.37.10` and confirm the request in AdGuard's query log. Also verify that ordinary DNS requests from the device appear there.
- Confirm that the public IPv4 address is the VPN server's exit address. On an IPv6-capable network, verify that public IPv6 connections fail while the tunnel is active. If IPv6 still works outside the VPN, enable the platform's leak protection or block IPv6 locally.
- Confirm that the AdGuard admin page at `http://10.13.37.10:3000` is unreachable over the VPN. The host's loopback URL should still work.

## Operations

| Action | Docker | Rootful Podman |
| --- | --- | --- |
| Apply configuration changes | `make up` | `sudo podman-compose up -d` |
| Follow logs | `make logs` | `sudo podman-compose logs -f` |
| Restart existing containers | `make restart` | `sudo podman-compose restart` |
| Stop and retain volumes | `make down` | `sudo podman-compose down` |

Compose starts the resolver as `_unbound` with all capabilities dropped. Keep that user setting in place. The resolver configuration skips a second user switch. Keep the `unbound_iana` volume writable by `_unbound` so it can update the DNSSEC trust anchor.

If you change only the firewall file, recreate `stargate` with `docker compose up -d --force-recreate stargate` or the corresponding Podman command to reload the bind mount. Never load the container firewall directly on the host.

### Updating images

All three services use `:latest`. Pulling downloads the current images. Run `up` afterwards to apply them. Restarting an existing container keeps its original image. Updating the gateway may briefly interrupt VPN connections.

For Docker, run `make update` or the equivalent commands below.

```bash
docker compose pull && docker compose up -d
```

For rootful Podman, run both commands with sudo.

```bash
sudo podman-compose pull && sudo podman-compose up -d --force-recreate
```

These commands retain named volumes and bind-mounted configuration.

### Offline checks

Validate the Compose file with `docker compose --env-file .env-example config -q` or `podman-compose --env-file .env-example config -q` before deployment.
