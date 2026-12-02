# Ce que l'open source apporte (et ce qu'il ne peut pas)

## Rendre la clé « carte Wi-Fi » comme les autres

| Projet | Ce qu'il fait | Utilisable ici ? |
|---|---|---|
| **itlwm / AirportItlwm** (OpenIntelWireless) | kext qui s'intègre à `IO80211Family` : vraie carte Wi-Fi, menu Wi-Fi, scan | **non** : kext tiers, et sur Apple Silicon tous les kexts tiers sont bloqués sauf « Sécurité réduite » + redémarrage. Contraire à notre règle (SIP activé). |
| **DriverKit `IOUserNetworkEthernet`** | une interface Ethernet apparaît dans Réglages Réseau (confirmé par les forums Apple) | partiellement : l'interface apparaît, mais notre démon ne peut pas s'y connecter (`0xe00002f0`). La voie documentée reste « objet contrôle + instance Ethernet ». |
| **mt76 (Linux/OpenWrt)** | initialisation, calibration, descripteurs TX/RX, réordonnancement A-MPDU (`agg-rx.c`) | **oui** : c'est notre base ; `agg-rx.c` a servi au réordonnancement. |

Conclusion : sur ce Mac, la clé ne peut pas être une « carte Wi-Fi » au sens d'Apple. Elle est une interface réseau réelle (`utun`) + notre pile. Toute solution « vraie carte Wi-Fi » exige de désactiver SIP → hors périmètre.

## Routage et partage

- macOS fait son **Partage Internet** avec `pf`, dans l'ancre `com.apple.internet-sharing/shared_v4` : modèle à imiter (règles `nat on <sortie> from <réseau> to any -> (<sortie>)`, `net.inet.ip.forwarding=1`).
- Notre point d'accès fait déjà cela (`ap/start.sh`, ancre `com.apple/mt76ap`).
- Mode carte : le bail DHCP est obtenu, l'interface est configurée ; la route par défaut est optionnelle (`MT76_ROUTE_DEFAULT=1`, case « Faire passer Internet par cette carte »).

## Ce qui reste à construire (pas d'équivalent open source réutilisable)

- Un **gestionnaire de routage** avec plusieurs sorties (clé A, clé B, interface du Mac) et des règles entrée → sortie.
- Le **superviseur multi-clés** (une interface pour le logiciel, les clés en sorties).
- Ces deux briques sont spécifiques : aucun projet macOS ne fournit cela pour une clé USB tierce.
