# Pilotes déposables et plusieurs clés

Deux objectifs distincts, et ce qu'il faut construire pour y arriver.

## 1. Un pilote = un fichier déposé dans un dossier

Aujourd'hui un backend se choisit à la compilation (`make BACKEND=...`). Pour un
pilote **déposable**, il faut une ABI de greffon :

```
A6210AP/
  drivers/
    mt7612u.dylib      ← clé MediaTek (fourni)
    une-autre.dylib    ← copié par l'utilisateur
```

- Chaque greffon exporte un symbole unique, par exemple
  `const struct mt_driver *mt_driver_entry(void);`
- Cette structure contient : un nom, une **table de correspondance**
  (VID/PID USB, ou vendor/device PCI) et la table des fonctions de
  `mt_dev.h` (open, start, channel, sta, key, tx, rx, calibrate).
- Le démon parcourt `drivers/`, `dlopen()` chaque fichier, vérifie une version
  d'ABI, lit la table de correspondance, et ouvre la clé avec le greffon qui
  reconnaît son identifiant.
- L'application propose « Importer un pilote… » : elle copie le `.dylib` dans
  `drivers/` (dossier de l'utilisateur) et le démon le charge au démarrage.
- Sécurité : greffons signés (ou au moins ad-hoc + empreinte affichée), jamais
  chargés en root sans confirmation explicite.

Travail : transformer `mt_dev.h` en **table de fonctions** (aujourd'hui des
fonctions libres), déplacer l'implémentation MT7612U derrière cette table,
écrire le chargeur `dlopen`, la vérification de version et l'import dans l'app.

## 2. Plusieurs clés, et du routage dans tous les sens

- **Un périphérique par clé** : `mt_dev` est déjà une instance (pointeur), mais
  le démon, le DHCP et le NAT sont uniques. Il faut un `mtap` par clé, donc
  plusieurs instances hostapd, chacune avec son SSID, sa bande et son
  sous-réseau (192.168.77.0/24, .78.0/24, .79.0/24).
- **Une seule interface réseau pour tout le logiciel** : un unique `utun`
  (« la carte du logiciel ») visible dans Réglages Réseau, quel que soit le
  nombre de clés. Chaque clé est une **sortie interne** ; le logiciel choisit la
  sortie et fait le NAT/le routage. C'est plus simple que d'avoir une interface
  par clé, et c'est la décision retenue.
- **Routage** : une table « entrée → sortie » choisie dans l'application
  (clé A → Internet, clé B → clé C, etc.), traduite en règles `pf` et en routes.
  C'est le vrai travail : la topologie change à chaque combinaison.
- **Interface graphique** : un onglet par clé, une page « Routage » avec les
  flèches entrée/sortie, et l'état par clé.

### Choisir une clé précise

`MT76_USB_LOCATION` (le `locationID` du registre USB, en `0x…` ou en décimal) désigne
la clé à ouvrir. Sans la variable, la première clé reconnue est prise.

```sh
ioreg -p IOUSB -l -w0 | grep -E '"USB Product Name"|"locationID"'
MT76_USB_LOCATION=0x00230000 build/mt76probe
```

L'emplacement dépend du port : il change si la clé est branchée ailleurs. Le
fonctionnement à plusieurs clés en même temps n'est **pas testé**.

## Ordre de mise en œuvre proposé

| Étape | Contenu | Effort |
|---|---|---|
| M1 | chargeur `dlopen` : **fait** (`daemon/hw/mt_loader.c`, généré par `tools/gen_loader.py`) | fait |
| M2 | `make plugin` + `PLUGIN=1 make daemon` + import depuis l'app : **fait** | fait |
| M3 | plusieurs instances (clé par clé), sous-réseaux séparés | 2-3 j |
| M4 | table de routage/NAT dans l'application | 2-3 j |

Le dossier des pilotes est `~/Library/Application Support/A6210AP/drivers`
(`MT76_DRIVERS` pour le changer) ; `make plugin` produit `mt7612u.dylib` et
l'application a un bouton « Importer un pilote… » qui le copie là.

Le démon livré dans le paquet reste **statique** : le chargement de pilote ne
s'active que pour un démon construit avec `PLUGIN=1 make daemon` (la bascule par
défaut attend un test matériel).

Tant que M1-M2 ne sont pas faits, l'ajout d'une clé reste une recompilation
(`make BACKEND=...`), ce qui marche déjà et est documenté dans
[03-autre-cle.md](03-autre-cle.md).
