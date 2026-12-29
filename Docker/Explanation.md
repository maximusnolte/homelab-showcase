# Docker Stacks Overview

This directory contains sanitized `docker-compose` configurations representing the containerized services running across my 2-node Proxmox homelab cluster. Multi-host deployment, monitoring, and updates are orchestrated centrally via **Komodo**.

All sensitive values (passwords, API keys, tokens, and internal domains/IPs) have been replaced with environment variable placeholders.

---
<img width="1851" height="1000" alt="image" src="https://github.com/user-attachments/assets/6211daa8-ef17-4947-ac03-e0112dd43012" />
---

## Folder Structure

### `networking/`
Handles ingress, reverse proxying, local DNS routing, and secure remote access across the cluster.
- **Nginx Proxy Manager:** Reverse proxy providing SSL termination and clean internal domain routing to hosted services.
- **Tailscale:** Zero-config mesh VPN for encrypted remote access to the homelab without exposing internal services to the public internet.

### `immich/`
Self-hosted photo and video management platform deployed with its own dedicated backend stack.
- **Components:** `immich_server`, `immich_machine_learning`, PostgreSQL (`pgvector`), and Redis/Valkey for caching and job queues.
- **Storage:** Persistent media volumes mounted from TrueNAS.

### `nextcloud/`
Private cloud storage and collaboration suite for personal files and documents.
- **Components:** Nextcloud (`stable`), MariaDB (`11`), and Redis (`alpine`) for transactional file locking and performance caching.
- **Access:** Exposed internally via the reverse proxy

### `media-server/`
Self-hosted streaming stack for organizing and playing personal media libraries.
- **Jellyfin:** Media server for local and remote streaming across client devices.
- **Streamystats** For Watching Monitoring and Graphs
- **Reclaimarr** For finding duplicate Files and unwatched Content

### `epaper/`
- **Kavita:** Lightweight server for reading and managing e-books, comics, and PDFs.
---

## Management & Architecture Notes

- **Orchestration:** Managed through **Komodo** (`komodo-core` + `komodo-periphery`) across two Docker VMs hosted on separate Proxmox nodes (`Dell PowerEdge T30` and `HP EliteDesk 800 G1`).
- **Networking:** Services are segmented into dedicated Docker bridge networks (e.g., `immich_default`, `nextcloud_default`, `media-net`) and interconnected across hosts via Proxmox SDN / VXLAN.
- **Security:** No direct database exposure, no `.env` secrets committed to version control, and remote access restricted behind Tailscale.
