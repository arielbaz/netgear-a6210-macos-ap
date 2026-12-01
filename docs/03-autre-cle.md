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

## En résumé

Changer de clé = écrire un backend `mt_dev.h` + rebâtir. Toute la partie
réseau (partie 2 : interfaces, DHCP, NAT, scan, fenêtre) reste identique.
