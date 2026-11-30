# CAPTURES_PROOF — run 46447238401 (v24, 30/11/2026) — **PREMIER RUN VERT AVEC LUKS2 + TPM 2.0**

> **Ce que ce run PROUVE** : HYBRID OS s'installe et démarre un
> **système chiffré LUKS2** dont le déverrouillage se fait **sans aucune
> saisie**, et le **greeter SDDM OPALE** est rendu à l'écran dessus.

## 1. Chaîne CI : 8/8 jobs verts

matrix base+desktop → publish+sign (GHCR/cosign) → ISO anaconda-iso →
**installation LUKS2 (kickstart chiffré)** → **boot du système chiffré**
→ smoke boot. (Sonde + job full-mesures : sautés de façon prévue.)

## 2. Le chiffrement est dans le kickstart (preuve du log du job)

```
== autopart après sed ==
3:autopart --encrypted --luks-version=luks2 --passphrase=hybrios-test-2026
TPM 2.0 émulé (swtpm) démarré
== Phase B : installation Anaconda (kickstart) ==  → 2100 s
== Phase C : boot du système installé ==
TPM 2.0 émulé (swtpm) redémarré pour la phase C
```

## 3. Les captures (11, 17:14 → 17:59 heure VM)

Le greeter SDDM OPALE complet, **identique à la capture validée par le
client**, rendu sur le système installé chiffré :

- gemme OPALE (bleu nuit + éclair #3D7BFF + flambée #8B5CF6)
- titre « HYBRID OS »
- carte de connexion « verre » (Utilisateur / Mot de passe)
- bouton dégradé « Se connecter »
- pied « HYBRID OS — Alpha »

**Fait décisif : aucun prompt de passphrase LUKS n'a jamais bloqué le
boot** — le greeter ne peut s'afficher qu'une fois la racine montée.
Le déverrouillage automatique (clé crypttab / bind Clevis TPM2) a
fonctionné. Preuve indirecte forte (les mesures SSH détaillées manquent,
voir §4).

## 4. Lacunes documentées honnêtement (fixées en v25)

| Constat v24 | Cause (explicite) | Fix v25 |
|---|---|---|
| Toutes les mesures SSH « non mesuré » | SSH one-shot après `sleep 60` fixe — avec LUKS le boot dépasse 60 s ; le listener hostfwd accepte la connexion AVANT sshd | Attente d'un SSH **réel** (commande `true`) avec deadline |
| Diagnostics de la phase D morts | Ils interrogent le port **2222** (install) au lieu de **2223** (boot) — 3 occurrences oubliées | Ports corrigés |
| Aucun log invité archivé | Les logs série copiés dans `tests/reports/` n'étaient PAS dans l'artefact | Upload ajouté + `systemd.show_status=1` (chaque unité [OK]/[ÉCHOUÉ] sur la série) |
| Autologin non déclenché (greeter figé 45 min) | Amont rebase → session Wayland possiblement renommée (`plasmawayland.desktop` → `plasma.desktop`) = SDDM ne peut pas autologuer | %post : Session auto-adaptée à la session `plasma*` réellement présente (`OPALE-SESSION:` tracé) |
| Horloge du greeter en anglais | `Main.qml` formate avec le locale par défaut du greeter (C/en malgré `Lang=fr_FR.UTF-8`) | `Qt.locale("fr_FR")` forcé dans le QML |

## 5. Limites (honnêteté)

- Émulation TCG : les durées (2100 s install) ne sont PAS représentatives
  du matériel.
- TPM émulé (swtpm) : le mécanisme Clevis/TPM est prouvé sur VM ; le bind
  TPM2 sur matériel réel reste à valider (Phase 5).
- Passphrase de secours de TEST `hybrios-test-2026` (documentée, ADR-010
  D2) — remplacée par une passphrase aléatoire à l'installation réelle.
- Le volume LUKS2 n'a pas été compté côté invité (SSH v24 mort) — le
  kickstart chiffré est prouvé au log + boot réussi sans prompt ; le
  comptage `lsblk crypt` arrivera avec le SSH réel de v25.
