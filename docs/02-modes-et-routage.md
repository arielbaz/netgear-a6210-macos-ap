# Partie 2 — Modes d'utilisation, routage et intégration macOS

Cette partie utilise la clé (partie 1) pour en faire un **point d'accès / un
répéteur** ou une **carte Wi-Fi cliente**, avec le routage et le partage de
connexion.

## Frontière avec la partie 1

La partie 1 est une bibliothèque autonome (`make lib` → `build/libmt76sta.a`,
sans aucun symbole réseau). Cette partie-ci est `make netlib` →
`build/libmt76net.a` : interfaces réseau, DHCP, NAT, glue wpa_supplicant. Le
démon final lie les deux (`make daemon`).

Les deux parties ne se mélangent pas ; elles se parlent par une seule interface,
`daemon/hw/mt_dev.h` :

```
partie 1 (la clé)                    partie 2 (l'utilisation)
─────────────────                    ────────────────────────
mt_dev_open/start  ──────────────►   deux clients possibles :
mt_dev_set_channel                     • ap/driver_mt76ap.c   (hostapd, point d'accès)
mt_dev_sta_add/remove                  • daemon/wpa/driver_mt76.c (wpa_supplicant, carte cliente)
mt_dev_set_key     ◄──────────────   qui choisissent le canal, les stations, les clés
mt_dev_tx / mt_dev_parse_rx           et ajoutent DHCP, NAT, feth/BPF, menu
```

- La partie 1 ne connaît ni hostapd, ni `feth`, ni `pf`, ni le DHCP. Elle sait
  seulement émettre et recevoir des trames 802.11.
- La partie 2 ne touche jamais aux registres ni à l'USB. Elle transforme des
  trames Ethernet en trames 802.11 (SNAP, chiffrement) et inversement.
- Une seule des deux utilisations tourne à la fois : hostapd **ou**
  wpa_supplicant se lie à la clé ; `ap/start.sh` et `scripts/mt76-up.sh`
  s'arrêtent mutuellement.
- Le point de passage des données est la même mémoire USB : `mt_dev_parse_rx`
  remonte les trames, le pilote de la partie 2 décide quoi en faire (hostapd,
  DHCP, relais Ethernet).

## Vérifié sur matériel

- 2,4 GHz : l'AP démarre en canal 6/HT20, émet ses beacons (`beacons ok, err 0`)
  et voit les sondes des clients ; réception vérifiée par `mt76probe` (canaux 5-13).
- 5 GHz : AP en canal 36/VHT80, beacons et clients ; réception vérifiée
  (`mt76probe`, canaux 36 et 44).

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

## La carte réseau visible dans Réglages Réseau

Le mode « Carte Wi-Fi » de l'application crée une **vraie interface IP** `utunN`
(sans extension système, donc sans panic), utilisable par les applications.
macOS **ne la liste pas** dans Réglages > Réseau (vérifié avec
`networksetup -listallnetworkservices`).

```sh
MT76_UTUN_ADDR=10.0.0.2 MT76_UTUN_GW=10.0.0.1 sudo -E scripts/mt76-up.sh --netif utun
```

La fenêtre garde un **menu de scan indépendant** de celui de macOS : « Rechercher »
lance un scan sur la clé et liste les réseaux (SSID, chiffrement, signal) ; « Connecter »
demande le mot de passe et associe la carte via `mt76cli` (wpa_supplicant), sans
toucher au Wi-Fi du Mac.

Le backend (`daemon/netif/netif_utun.c`) fait le pont IP ↔ Ethernet : il apprend
la MAC de la passerelle par ARP, répond aux ARP pour sa propre adresse et
envoie un paquet IP par trame Ethernet. La fenêtre graphique fournit les deux
adresses et le bouton Démarrer/Arrêter.

Depuis 0.2.0, le démon de carte fait aussi un **client DHCP** : une fois associé,
il demande un bail au point d'accès (`daemon/wpa/dhcp_client.c`), puis configure
l'interface avec l'adresse, le masque et la passerelle reçus. Le routeur par
défaut n'est **pas** modifié par défaut. Pour faire passer tout le trafic par la
carte, lance le démon avec `MT76_ROUTE_DEFAULT=1` : il ajoute la route par défaut
via l'interface et la retire à l'arrêt. À n'utiliser que si le réseau visé a bien
Internet, sinon le Mac le perd.

Limites : c'est une interface de type « tunnel », pas une carte Wi-Fi (pas de
menu Wi-Fi, pas de scan) ; les adresses sont à fournir ; le chemin ARP/utun n'est
pas encore testé sur matériel.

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

## Agrégation en réception

Le pilote accepte désormais l'ADDBA entrant d'un client (TID 0) et réordonne les
sous-trames A-MPDU par numéro de séquence, avec une fenêtre de 16 trames et un
délai de 100 ms avant de sauter une trame manquante. Le matériel est prévenu par
`mt_dev_set_rx_ba()`. Non testé en charge.

## Vérifier le mode carte

```sh
scripts/card-test.sh          # 40 s : démon, interface, association, bail DHCP
scripts/card-test.sh 90
```

Le script passe par le service root (aucun mot de passe), lit
`/var/log/a6210-card.log` et arrête la carte à la fin.

## Routage

`scripts/route.sh` (installé par le paquet) :

```sh
scripts/route.sh status                 # sortie par défaut, interfaces, règles NAT
sudo scripts/route.sh nat 192.168.77.0/24 utun5
sudo scripts/route.sh default utun5
sudo scripts/route.sh clear
```

La fenêtre a un bouton « État du routage » qui affiche le résultat de `status`.
C'est la brique de base pour la table entrée → sortie du superviseur multi-clés.

## Ce qui n'est pas fait ici

- Le trafic de groupe est copié et chiffré pour chaque client (une émission avec
  la clé de groupe serait plus économe).
- La bitmap TIM n'annonce qu'un identifiant d'association : la livraison en
  veille est imparfaite au-delà du premier client.

## Intégration macOS : Réglages Réseau et Partage Internet

> **Mise à jour du 2026-12-02** : l'extension réécrite (`MT76Control` + instance
> Ethernet, version 11) crée une carte `enX` listée dans Réglages Réseau ; DHCP,
> ping et HTTP vérifiés sur un Mac, en signature de développement. Le paquet ne la
> contient pas. Le Partage Internet n'est pas testé. La suite décrit l'état
> antérieur.

C'est le second volet de cette partie : faire utiliser la clé par macOS lui-même.

| Attendu | État |
|---|---|
| La clé apparaît dans Réglages > Réseau | **non** |
| La clé est proposée dans Partage Internet | **non** |
| Wi-Fi natif (menu Wi-Fi, scan) | **impossible** pour un pilote tiers |
| Le Mac partage sa connexion via le point d'accès | **oui**, par NAT logiciel (`pf` + DHCP intégré), pas par le panneau Partage Internet |

Pourquoi c'est bloqué :

1. Apple ne permet pas à un pilote tiers de se présenter comme une carte
   **Wi-Fi** (`IO80211` reste privé).
2. Le seul chemin public, `IOUserNetworkEthernet` (NetworkingDriverKit), décrit
   une carte **Ethernet**, pas Wi-Fi.
3. Cette famille refuse les clients IOKit : `IOServiceOpen` renvoie
   `0xe00002f0` (`kIOReturnNotFound`) avant même d'appeler notre code — vérifié
   sur ce Mac, avec `allow-any-userclient-access` signé.
4. La voie documentée par Apple est un objet « contrôle » qui crée l'instance
   Ethernet séparément : réécriture de l'extension.

L'expérience vit dans `dext/` (extension `MT76Ethernet`) et `app/` (app MT76 qui
l'installe) ; elle n'est **pas installée**. Un plantage en boucle avait provoqué
un panic (régions partagées épuisées) ; la cause du plantage est corrigée, mais
le refus d'`IOServiceOpen` subsiste. Ne pas réinstaller sans accord explicite et
sans sauvegarde Time Machine.

La réécriture qui débloquerait : un `MT76Control` (IOService, accepte les
clients) qui crée l'instance `IOUserNetworkEthernet` ; le démon parle au
contrôle, macOS fait DHCP/NAT. Coût : plusieurs jours, résultat limité à une
carte **Ethernet**, risque de panic encore présent.

En attendant, le partage fonctionne déjà en espace utilisateur : c'est ce que
fait `ap/start.sh` (NAT `pf` + DHCP du pilote).
