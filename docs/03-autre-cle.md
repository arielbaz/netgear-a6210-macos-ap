# Utiliser une autre clé : ce qu'il faut remplacer

Oui, les couches hautes sont indépendantes de la puce. Le contrat est un seul
fichier : **`daemon/hw/mt_dev.h`**.

## Ce qui est réutilisable tel quel

| Couche | Contenu | Dépend de la puce ? |
|---|---|---|
| 802.11 | `daemon/wlan/` : trames, WPA2/CCMP, débit, réordonnancement | non |
| Interfaces | `daemon/netif/` : `test`, `feth`, `utun`, `dext` | non |
| Point d'accès | `ap/driver_mt76ap.c` (hostapd), DHCP, NAT, menu | non |
| Carte cliente | `daemon/wpa/`, `scripts/mt76-up.sh` | non |
| Graphique | `ap/dashboard.swift`, `ap/menu.swift` | non |

## Ce qu'il faut réécrire

Un backend matériel qui implémente `mt_dev.h` pour la nouvelle clé :

```
mt_dev_open/close      init du bus, firmware, calibration
mt_dev_start/stop      démarrage radio
mt_dev_set_channel     canal + largeur
mt_dev_sta_add/remove  entrée par station (WCID ou équivalent)
mt_dev_set_key         clés CCMP par station et de groupe
mt_dev_tx              envoi d'une MPAU (TXWI propre à la puce)
mt_dev_parse_rx        réception (RXWI propre à la puce)
mt_dev_calibrate/mac_check/scan_done
```

C'est là que se trouve l'essentiel du travail : USB/DMA, firmware, EEPROM,
calibration, format des descripteurs TX/RX.

## Limites actuelles du contrat

- Les énumérations `mt_phy`, `mt_rate`, `mt_width` et le modèle « WCID par
  station » sont ceux de MediaTek ; une puce d'une autre famille demandera
  quelques ajouts à `mt_dev.h`.
- Le pilote hostapd ne gère qu'un BSS et suppose WPA2-CCMP.
- `ap/build.sh` recompile hostapd avec `ap/driver_mt76ap.c` : changer de backend
  ne demande pas de retoucher hostapd, seulement la bibliothèque liée.

## Brancher un autre backend

Le backend est un fichier de build : `backends/<nom>.mk`.

```sh
cp backends/mt7612u.mk backends/ma-cle.mk
#   BACKEND_NAME  nom affiché
#   BACKEND_OBJ   objets qui implémentent mt_dev.h (copie, USB, firmware)
#   BACKEND_LIBS  frameworks à lier
make BACKEND=ma-cle lib netlib daemon
BACKEND=ma-cle ap/build.sh      # hostapd pour cette clé
make BACKEND=ma-cle backend-lib # la couche matérielle seule
```

Ce que le nouveau backend doit fournir : les fonctions de `mt_dev.h`. Ce qu'il
n'a pas à toucher : `daemon/wlan/`, `daemon/netif/`, `daemon/wpa/`, `ap/`, la
fenêtre graphique. `make backends` liste les backends présents.

## Pilote déposable et plusieurs clés

Le choix ci-dessus se fait à la compilation. Pour un pilote **déposé dans un
dossier** et pour **plusieurs clés en même temps**, voir
[04-pilotes-et-multi-cles.md](04-pilotes-et-multi-cles.md) : c'est une ABI de
greffon et plusieurs instances, pas encore réalisé.

## L'intérêt pour les autres modèles

Un seul programme, plusieurs clés : la partie 2 (interfaces, DHCP, NAT, scan,
fenêtre) et la couche 802.11 ne changent pas d'un adaptateur à l'autre. Ajouter
une clé, c'est écrire un backend qui respecte `mt_dev.h`, pas réécrire
l'application. Les identifiants USB sont déjà centralisés dans le backend
(`daemon/usb/mt_usb.m`), et `make plugin` produit le même backend en
bibliothèque chargeable, brique de base du pilote déposable.

Ce qui aide pour écrire un backend : sources Linux `mt76`, datasheet ou carte
des registres, capture USB d'un pilote qui fonctionne, et le fichier `.inf` du
constructeur (identifiants, firmware, réglages GPIO/EEPROM). Un pilote Windows
**signé ne peut pas être utilisé tel quel** : format `.sys` incompatible,
modèle noyau différent, signature sans valeur pour macOS ; il ne sert que de
documentation, et sa licence interdit en général la redistribution.

## En résumé

Changer de clé = écrire un backend `mt_dev.h` + rebâtir. Toute la partie
réseau (partie 2 : interfaces, DHCP, NAT, scan, fenêtre) reste identique.
