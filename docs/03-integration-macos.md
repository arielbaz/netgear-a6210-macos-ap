# Partie 3 — Intégration macOS : Réglages Réseau et Partage Internet

Objectif : que la clé apparaisse comme une carte réseau du Mac et que le partage
de connexion macOS puisse l'utiliser. C'est un **sujet distinct** des parties 1
et 2, et il est aujourd'hui bloqué par macOS.

## État

| Attendu | État |
|---|---|
| La clé apparaît dans Réglages > Réseau | **non** |
| La clé est proposée dans Partage Internet | **non** |
| Wi-Fi natif (menu Wi-Fi, scan, réseaux) | **impossible** pour un pilote tiers |
| Le Mac partage sa connexion via le point d'accès | **oui**, par NAT logiciel (partie 2), pas par le panneau Partage Internet |

Le partage fonctionne donc déjà — mais en espace utilisateur : `pf` + DHCP
intégré, pas le « Partage Internet » de macOS.

## Pourquoi ce n'est pas possible aujourd'hui

1. Apple ne permet pas à un pilote tiers de se présenter comme une carte
   **Wi-Fi** (pas de famille DriverKit Wi-Fi ; `IO80211` reste privé).
2. Le seul chemin public est `IOUserNetworkEthernet` (NetworkingDriverKit), qui
   crée une carte de type **Ethernet**, pas Wi-Fi.
3. Cette famille **refuse les clients IOKit** : `IOServiceOpen` renvoie
   `0xe00002f0` (`kIOReturnNotFound`) avant même d'appeler notre code. C'est
   vérifié sur ce Mac, avec `allow-any-userclient-access` pourtant signé.
4. Apple documente une architecture différente : un objet « contrôle » qui crée
   l'instance Ethernet séparément. C'est une réécriture de l'extension.

## Historique de l'expérience

- `dext/` : extension DriverKit (`MT76Ethernet`) + `app/` : l'app MT76 qui
  l'installe. **Non installée** aujourd'hui.
- Un plantage en boucle de l'extension a épuisé les régions partagées du noyau
  et provoqué un **panic**. Cause du plantage corrigée depuis (pointeur nul dans
  les rappels TX), mais le blocage `IOServiceOpen` reste.
- Règle : ne pas réinstaller l'extension sans accord explicite et sans sauvegarde
  Time Machine.

## La réécriture qui débloquerait (non faite)

```
IOUserResources ──► MT76Control (IOService, accepte les clients)
                         └─► crée une instance MT76Ethernet (IOUserNetworkEthernet)
                                └─► carte Ethernet visible dans Réglages Réseau
```

Le démon parlerait au contrôle, le contrôle créerait l'interface, et macOS
ferait DHCP/NAT via le panneau Partage Internet. Coût : plusieurs jours,
résultat toujours limité à une carte **Ethernet**, et risque de panic encore
présent.

## Conclusion

Les parties 1 et 2 suffisent pour un point d'accès fonctionnel. La partie 3
demande une décision : soit on réécrit l'extension « contrôle + Ethernet », soit
on garde le NAT en espace utilisateur, qui rend déjà le service.
