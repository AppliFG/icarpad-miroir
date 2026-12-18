# ICARPAD Miroir

Recopie de l'écran de l'iPhone sur l'iPad mini 4, pour un usage personnel en voiture.

- **ICARPAD Envoi** (iPhone) : capture tout l'écran avec la diffusion ReplayKit d'Apple et l'envoie en H.264.
- **ICARPAD** (iPad, iPadOS 15) : se connecte à l'iPhone (172.20.10.1 sur le partage de connexion, ou Bonjour sur le même Wi-Fi) et affiche l'image.

Limite : on voit l'écran de l'iPhone, mais on ne peut toucher que sur l'iPhone.

## Compilation

Aucun Xcode n'est nécessaire sur le Mac : GitHub Actions compile les deux applis à chaque envoi de code
(onglet Actions › dernier passage › fichier `ICARPAD-ipa`). Les .ipa ne sont pas signés.

## Installation

Avec Sideloadly sur le Mac et un Apple ID gratuit : un .ipa par appareil, à réinstaller tous les 7 jours.
