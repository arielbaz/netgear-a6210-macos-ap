# Écrire un pilote pour une autre clé Wi-Fi

Guide pratique. Le contrat technique est détaillé dans
[03-autre-cle.md](03-autre-cle.md) et le chargement à l'exécution dans
[04-pilotes-et-multi-cles.md](04-pilotes-et-multi-cles.md).

## État des clés essayées

| Clé | Puce | USB | État |
|---|---|---|---|
| Netgear A6210 | MediaTek MT7612U | `0846:9053` | Pilote dans ce dépôt. Fonctionne, débit très variable (voir plus bas) |
| « 802.11ac NIC » | Realtek RTL8811CU | `0bda:c811` | **Pas de pilote ici.** Essai seulement, non utilisable au quotidien |

### Débits mesurés (une box, un seul lieu, peu de mesures)

| Liaison | Réception | Émission |
|---|---|---|
| Wi-Fi interne du Mac | 215-235 Mbit/s | 107-143 Mbit/s |
| MT7612U, mode carte | 1-5 Mbit/s | environ 3 Mbit/s |
| MT7612U, mode carte, 5 GHz, A-MPDU limité à 64 Ko (une série de 3) | 12-33 Mbit/s | non mesurée |
| RTL8811CU, essai 5 GHz 802.11n | 4-9 Mbit/s | 5-7 Mbit/s |

Le projet d'origine annonce 275-363 Mbit/s en réception pour le MT7612U en
5 GHz 80 MHz : l'écart avec nos mesures n'est pas expliqué.

## Marche à suivre

1. **Identifier la puce**, pas seulement le modèle :
   `ioreg -p IOUSB -l -w0 | grep -E '"USB Product Name"|"idVendor"|"idProduct"'`
   (valeurs en décimal).
2. **Trouver un pilote de référence** (Linux, projet en espace utilisateur) et
   **vérifier sa licence**. Ce dépôt est en GPL-3.0-or-later : du code
   « GPL-2.0-only » ne peut pas y être copié.
3. **Démarrer par étapes**, en validant chacune sur le matériel :
   ouverture USB, firmware, réception de balises, émission, authentification et
   association, WPA2, DHCP, débit.
4. **Implémenter `daemon/hw/mt_dev.h`** et créer `backends/<nom>.mk`.
5. **Mesurer** avant d'annoncer la clé comme prise en charge.

## Pièges rencontrés avec le RTL8811CU

- Sans accusé de réception matériel (adresse de la station programmée dans la
  puce), la box retransmet sans cesse.
- Une demande d'association sans élément HT/WMM limite la box au 802.11a/g.
- Sans réponse aux demandes ADDBA, il n'y a pas d'agrégation : le débit reste bas.
- Écrire une ligne de journal par paquet émis est à éviter.
- En 2,4 GHz, une série d'essais s'est associée sans obtenir d'adresse IP :
  cause inconnue.
- Sur macOS, un processus administrateur ne peut pas lire `~/Documents` :
  copier les fichiers d'essai dans un dossier temporaire privé.

## Fichier « Importer un pilote » de l'application

L'onglet « Avancé » accepte une **description** JSON :

```json
{"name": "Ma clé", "usb": "0bda:c811", "driver": "nom-du-pilote"}
```

Elle sert seulement à reconnaître et nommer la clé : aucun code n'est chargé.
