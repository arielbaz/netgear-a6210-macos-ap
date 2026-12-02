# Partie 1 — La clé USB : du matériel à la 802.11

Cette partie ne s'occupe **que de la clé** : la faire parler, charger son
firmware, régler la radio, émettre et recevoir des trames 802.11. Elle ne sait
rien du point d'accès, du NAT ni du menu.

## Matériel

- Netgear A6210, MediaTek **MT7612U** (MediaTek MT76x2U), USB `0846:9053`.
- Deux flux, 2,4 et 5 GHz, 802.11ac. Le firmware est dans `firmware/`
  (`mt7662.bin`, `mt7662_rom_patch.bin`).

## Où c'est

| Chemin | Rôle |
|---|---|
| `third_party/mt76/` | code mt76 d'origine (phytique, calibration, MCU, EEPROM), non modifié |
| `compat/` | petit adaptateur pour compiler ce code mt76 hors du noyau Linux |
| `daemon/hw/` | `mt_bus.c` (accès registres), `mt_dev.c` (démarrage, canaux, clés, TX/RX, gain) |
| `daemon/usb/` | transport USB (files, urb) |
| `daemon/wlan/` | couche 802.11 en espace utilisateur : trames, cryptographie, débit, réordonnancement |
| `daemon/wpa/` | pilote `wpa_supplicant` (mode client) branché sur la même couche |
| `tools/` | `mt76probe`, `mt76txcheck` : outils de diagnostic direct |

## Construire et tester la clé seule

Cette partie est une **bibliothèque autonome** : `make lib` produit
`build/libmt76sta.a`, qui ne contient **aucun** symbole réseau (pas de `netif`,
pas de hostapd, pas de DHCP). Elle s'utilise seule, avec `daemon/hw/mt_dev.h`
comme seule interface.

```sh
make lib        # partie 1 seule : build/libmt76sta.a
make            # bibliothèques + outils
build/mt76probe # ouvre la clé, charge le firmware, affiche ASIC/EEPROM/canaux
```

`build/mt76probe` est le test de référence de cette partie : s'il liste les
canaux et le réseau, la clé et la couche matérielle fonctionnent. Il tourne
**sans root** (accès USB en espace utilisateur).

Vérifié sur la clé de test : firmware chargé, EEPROM lue, réception en 2,4 GHz
(canaux 5 à 13) et en 5 GHz (canaux 36 et 44).

## Journal

Les lignes utiles commencent par `mt76:` (outils) ou `mtap:` (pilote du point
d'accès, voir partie 2). Le débit, le MCS et le signal par station sont dans ces
lignes.

## Autre clé

Toute cette partie est remplaçable : le contrat est `mt_dev.h` et les couches
hautes n'en dépendent pas. Voir [03-autre-cle.md](03-autre-cle.md).

## Limites de cette partie

- Une seule interface radio à la fois (pas de scan concurrent).
- Pas d'agrégation en réception (ADDBA entrant refusé, statut 37).
- Pas de lecture du bouton WPS de la clé (GPIO non documenté).
