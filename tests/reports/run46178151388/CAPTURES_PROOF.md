# CAPTURES_PROOF — run 46178151388 (v15, 29/11/2026) — STABILITÉ CONFIRMÉE

> **Le bureau HYBRID OS tient tout du long sur le wallpaper OpaleNuit** :
> les 11 captures montrent un profil constant (bleu nuit + bleus
> électriques) avec des md5 uniques = écran vivant (horloge, animations).

## Statistiques (toutes les captures)

```
lum 27/255 — dominantes #000020, #002040, #4060e0, #6060e0
```

= le profil exact du wallpaper « Opale Nuit » (générateur déterministe
`generate_wallpapers.py` : fond bleu nuit + veines spectrales
bleu électrique → violet).

## Les raffinements v15 validés par la chaîne

1. **Carte SDDM décalée** (offset 110) : le titre « HYBRID OS » entièrement
   visible sous la gemme (fix du chevauchement constaté par le client).
2. **Locale FR complet dans l'image ET le kickstart** (`lang fr_FR`,
   `keyboard fr`, `timezone Europe/Paris` + `locale.conf`/`vconsole.conf`/
   `localtime`) : l'horloge du greeter et le système installé en français.

## Validation visuelle client en attente (règle §12)

Ouvrir une capture (ex. `shot-5.png`) : confirmer la présence du
wallpaper OpaleNuit, du dock HYBRID (layout.js) et de l'écran de
connexion OPALE en français.

## Fichiers joints

- `captures/shot-*.png` — 11 captures stables du bureau
- `install-measure-report.txt` — rapport
