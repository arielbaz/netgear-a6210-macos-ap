# Partie 2 — Modes d'utilisation et routage

Cette partie utilise la clé (partie 1) pour en faire un **point d'accès / un
répéteur** ou une **carte Wi-Fi cliente**, avec le routage et le partage de
connexion.

## Mode point d'accès / répéteur

C'est le mode principal : la clé diffuse un réseau, les appareils s'y connectent
et sortent par la connexion du Mac.

| Élément | Où | Rôle |
|---|---|---|
| Pilote hostapd | `ap/driver_mt76ap.c` | branche hostapd sur la couche matérielle ; stations, clés, DHCP, NAT |
| Script de démarrage | `ap/start.sh` | paire `feth`, NAT `pf`, redirection IP, lance hostapd |
| Remise à zéro | `ap/reset.sh` | arrête et défait NAT/pf/redirection même après un plantage |
| Service root | `ap/install-helper.sh`, `ap/ctl.sh` | démarrer/arrêter/WPS sans mot de passe |
| Application | `ap/menu.swift`, `ap/dashboard.swift` | fenêtre graphique et menu barre des menus |

### Fonctionnement réseau

- Le Mac garde sa connexion (par exemple `en0`).
- `start.sh` crée deux interfaces `feth` reliées entre elles, met
  `192.168.77.1` sur l'une et active `net.inet.ip.forwarding`.
- `pf` fait du NAT entre `192.168.77.0/24` et l'interface de sortie.
- Le pilote fait le **DHCP intégré** (baux 192.168.77.10 → 192.168.77.136 par
  défaut) et relaie les trames des clients vers la paire `feth`.
- Le sous-réseau est donc **séparé** de celui du Mac : ce n'est pas un répéteur
  transparent, mais il peut porter le même nom et le même mot de passe que le
  Wi-Fi du Mac (« même SSID »).

### Clients, adresses, réservations

`build/ap/dhcp.conf` (facultatif) :

```
start=192.168.77.10
end=192.168.77.136
lease=3600
reserve=AA:BB:CC:DD:EE:FF=192.168.77.50
```

Jusqu'à 127 clients simultanés (une entrée WCID matérielle par client). Le menu
affiche chaque appareil : MAC, signal, MCS, IP.

### Commandes

```sh
sudo ap/start.sh     # premier plan, Ctrl-C arrête et restaure
sudo ap/reset.sh     # après un plantage
ap/menu.sh           # construit et installe l'application graphique
```
Journaux : `/var/log/a6210-ap.log`, `/var/log/a6210-helper.log`.

## Mode carte Wi-Fi cliente

La clé sert de deuxième carte Wi-Fi pour le Mac (« Utiliser comme 2e carte
Wi-Fi » dans l'app) :

```sh
sudo scripts/mt76-up.sh              # interface réseau réelle (netif=feth)
scripts/mt76-up.sh --netif test      # sans root, DHCP et ping de test internes
```

Le démon est `build/mt76wland` (wpa_supplicant + notre couche 802.11). Il se
connecte à un réseau comme une carte normale, mais **n'apparaît pas** dans
Réglages Réseau (voir partie 3).

## Ce qui n'est pas fait ici

- Plusieurs appareils : jusqu'à 127 en théorie, non testé en charge.
- Le trafic de groupe est copié et chiffré pour chaque client (une émission avec
  la clé de groupe serait plus économe).
- La bitmap TIM n'annonce qu'un identifiant d'association : la livraison en
  veille est imparfaite au-delà du premier client.
