# MMI : interface joueurs (conception)

Statut : plan et maquette uniquement. Aucun code d'application n'est écrit, aucun script existant n'est modifié.
Maquette : `docs/maquette.html` (à ouvrir dans un navigateur, données d'exemple).

## 1. Choix technique

**Recommandé : fenêtre Windows en PowerShell 5.1 + Windows Forms**, lancée par `setup.bat` (qui existe déjà).

Pourquoi :
- PowerShell 5.1 et .NET Framework sont déjà sur Windows 11 : le joueur n'installe rien (contrainte : « rien à installer »).
- `setup.ps1` est PowerShell : l'interface l'appelle telle quelle (`powershell -File setup.ps1 ...`), sans le réécrire. Ses fonctions (Java, NeoForge, mods, configs, serveurs) restent la seule source de vérité.
- Le code du profil est déjà écrit en PowerShell/JSON ; pas de second langage à maintenir.

Écartés :
- Python + tkinter : oblige à installer Python chez chaque joueur.
- Electron / .NET SDK : lourds, à installer ou à télécharger.
- Page HTML locale (serveur) : ouvre un port et un navigateur ; inutile pour 4 fonctions.

Point d'attention : `setup.ps1` n'écrit la RAM qu'à la **création** du profil (il garde la RAM si le profil existe). Les réglages RAM/Java de l'interface devront donc écrire `javaArgs` eux-mêmes dans `launcher_profiles.json` (et `launcher_profiles_microsoft_store.json`), launcher fermé. Cela ne modifie pas `setup.ps1`.

## 2. Écran et les 4 fonctions

Fenêtre unique, 3 onglets visibles + un bouton « Avancé » discret. Texte en français, gros boutons.

### Fonction 1 : Installer / mettre à jour

- Gros bouton **« Installer / mettre à jour le pack »** : lance `setup.ps1` (sans `-Local`, donc depuis GitHub) et affiche sa sortie en clair (lignes `- ...`, `[ERREUR]` en rouge).
- Case **« Mises à jour automatiques »** (décochée par défaut ; « Jouer » compare la version installée à GitHub et propose la mise à jour).
- Ligne d'état : « Pack à jour (version du 25/12/2026 18:02) » ou « Mise à jour disponible ».

Quand a lieu la vérification (à implémenter) :
- à l'ouverture de l'interface ;
- si la case est cochée, au démarrage de Windows via une tâche planifiée **de l'utilisateur** (pas besoin d'admin), toutes les 6 h au plus ;
- jamais pendant le jeu : la mise à jour est **reportée**.

Pour la comparaison, l'interface lit `modpack.json` sur GitHub (une requête HTTP sans identifiant, dépôt public) et compare le champ `generated` et le SHA1 avec la copie locale.

Si le jeu ou le launcher est ouvert :
- l'interface affiche « Ferme Minecraft pour mettre à jour (mise à jour en attente) » et un bouton « Réessayer » ;
- `setup.ps1` refuse déjà de tourner si le launcher est ouvert (message « Ferme le launcher Minecraft... ») ;
- **Point à corriger avant la réalisation** : `setup.ps1` teste seulement les processus `MinecraftLauncher` et `Minecraft`. Le jeu tourne en général sous `javaw.exe` : une partie de jeu peut ne pas être détectée. L'interface doit donc tester aussi `javaw.exe` dont la ligne de commande contient `modpacks\MMI`. À vérifier sur une machine réelle.

### Fonction 2 : Liste des mods installés avec recherche

- Source : `modpack.json`, 261 entrées (champs `name`, `file`, `url`, `size`, `sha1`). Une seule entrée a un `path` (mod hors CurseForge, copié depuis `extra-mods/`).
- Tableau à 2 colonnes : **Nom** (`name`) et **Fichier** (`file`) ; taille en Mo en option.
- Champ **Rechercher** : filtre en direct sur `name` et `file`, sans tenir compte des accents ni de la casse, affiche « 12 mods sur 261 ».
- Double-clic ou bouton « Ouvrir la page » : ouvre `url` dans le navigateur (si `url` est vide, rien).
- Les mods ajoutés à la main dans `%appdata%\.minecraft\modpacks\MMI\mods` ne sont pas dans `modpack.json` : ligne séparée « Mods ajoutés par toi (non gérés) », lecture seule.

### Fonction 3 : Proposer un mod

Formulaire : **Lien** (CurseForge ou Modrinth) + **Un mot** sur le mod (ex. « minimap »). Contrôles faits localement : le lien doit être `https://`, et le lien n'est pas déjà dans `modpack.json` (sinon « Ce mod est déjà dans le pack »).

Comparatif des canaux (le dépôt est public : aucun secret, aucun webhook, aucun token dans l'application, donc pas d'envoi direct depuis le PC du joueur vers Discord) :

| Canal | Compte requis pour le joueur | Secret dans l'app | Hôte et assistante voient | Avis |
|---|---|---|---|---|
| **A. Discord : texte prêt à coller + commande `/proposer` du bot** | Oui (compte Discord du serveur FAM) | Non (le token reste dans le bot) | Oui, salon dédié, le bot garde la trace (fichier lu par l'assistante) | **Recommandé** |
| B. Issue GitHub préremplie (lien `issues/new?title=...&body=...`) | Oui, compte GitHub | Non | Oui (via `gh`) | Écarté : exclut les joueurs sans compte GitHub, et expose leur pseudo en public |
| C. Formulaire externe sans compte (Google Forms / Tally, lien prérempli) | Non | Non | Oui (réponses chez le fournisseur) | Solution de secours si les joueurs n'ont pas Discord ; données chez un tiers, à valider avec toi |

Retenu : **canal A**. L'interface prépare le message (« MMI proposition : <lien> — <mot> — pseudo facultatif ») avec le bouton **« Copier »** et le colle dans le salon `#propositions` ; ou la commande `/proposer lien:<lien> mot:<mot>` dans le bot. Le bot n'a pas de commande de ce type aujourd'hui : c'est une tâche à réaliser dans `DiscordBot`.

Flux côté hôte et assistante :
1. Le bot (ou l'assistante) voit la proposition dans `#propositions`.
2. L'hôte décide ; si oui, il ajoute le .jar à l'instance CurseForge.
3. `publish.bat` (existant) met à jour `modpack.json`. Le mod apparaît chez les joueurs à la prochaine mise à jour.
Rien n'est publié automatiquement.

### Fonction 4 : RAM et arguments Java (profil « MMI - Serveur »)

Ce que `setup.ps1` écrit déjà (lignes 288-290) :
- RAM automatique : 10 Go si 30 Go+ de RAM, 6 Go si 15 Go+, 4 Go si 7 Go+, 2 Go sinon ; `-Xms` = `-Xmx`.
- `javaArgs` : `-XX:+UseZGC -XX:+ZGenerational -XX:+AlwaysPreTouch -XX:+DisableExplicitGC -XX:+ParallelRefProcEnabled`.

**Ce qu'il faut vraiment garder** (sources ci-dessous) :

| Option | Verdict | Raison |
|---|---|---|
| `-XX:+UseZGC` | Garder | Choix du ramasse-miettes |
| `-XX:+ZGenerational` | Garder (Java 21) | Sur JDK 21, le ZGC générationnel demande cette option ; par défaut à partir de JDK 23 ; option appelée à disparaître (JEP 490) |
| `-Xms` = `-Xmx` | Neutre | Fige la taille ; garde-le, c'est ce que fait setup |
| `-XX:+AlwaysPreTouch` | **Retirer** | Pré-remplit toute la mémoire au démarrage : démarrage nettement plus long avec un gros `-Xms` (exemple Red Hat : 68 s sur 16 Go) |
| `-XX:+DisableExplicitGC` | **Retirer** (non démontré utile) | Option pensée pour G1 ; aucun gain mesuré sous ZGC trouvé |
| `-XX:+ParallelRefProcEnabled` | **Retirer** (non démontré utile) | Option de G1 ; effet sous ZGC non documenté |
| Aikar's flags (G1) | **Ne pas ajouter** | Réglages pour G1 ; mélangés à ZGC ils n'ont pas de sens |

Conclusion : le seul jeu d'options utile démontré est **`-XX:+UseZGC -XX:+ZGenerational`**. Le reste, c'est « rien d'utile » ; ne pas présenter ces options au joueur.

Sources :
- JEP 439 (Generational ZGC) : https://openjdk.org/jeps/439
- JEP 474 (mode générationnel par défaut, JDK 23) : https://openjdk.org/jeps/474
- JEP 490 (suppression du mode non générationnel, option à retirer) : https://openjdk.org/jeps/490
- Red Hat, démarrage lent avec AlwaysPreTouch : https://access.redhat.com/solutions/2685771
- Aikar's flags, réglages G1 (pour info) : https://docs.papermc.io/paper/aikars-flags

Non vérifié : l'effet exact de `DisableExplicitGC` et `ParallelRefProcEnabled` sous ZGC. Un test de démarrage et de fluidité sur une machine réelle le confirmerait (à faire, non fait ici).

Écran RAM :
- Curseur ou liste de préréglages : **Automatique (recommandé)**, **Léger 4 Go**, **Standard 6 Go**, **Large 10 Go**. Les valeurs sont celles de `setup.ps1` ; aucune valeur n'a été mesurée ici.
- Avertissement si la RAM choisie dépasse la RAM totale moins 4 Go (« Trop de RAM pour ce PC, Windows va ralentir »).
- Bouton « Appliquer » : écrit `javaArgs` et `-Xms/-Xmx` dans le profil MMI ; demande de fermer le launcher avant (même contrôle que la fonction 1).
- Bouton « Remettre les réglages recommandés ».
- La fenêtre « Avancé » (caché) montre le texte exact de `javaArgs` en lecture seule, et un champ libre pour un utilisateur averti ; par défaut, rien n'est affiché.

## 3. Étapes de réalisation

1. Ajouter `MMI-Interface.ps1` (WinForms, à la racine du dépôt) et une ligne dans `setup.bat` ou un nouveau `MMI.bat`. Ne pas toucher à `setup.ps1`.
2. Lecture de `modpack.json` + recherche (fonction 2). Test : affichage de 261 entrées, filtre.
3. Bouton d'installation + case auto-update + état (fonction 1) ; vérification du launcher ouvert et de `javaw.exe`.
4. Tâche planifiée utilisateur (fonction 1) : création/suppression depuis la case à cocher.
5. Écriture des réglages RAM et `javaArgs` dans le profil MMI (fonction 4) ; test sur un profil de test, avec sauvegarde `.mmi-backup` comme le fait `setup.ps1`.
6. Proposition de mod (fonction 3) : message prêt à coller + copie ; côté `DiscordBot`, commande `/proposer` (tâche séparée, dans ce dépôt non touché).
7. Tests sur un PC Windows propre : installation, mise à jour, launcher ouvert, RAM.

## 4. Questions ouvertes

1. **Canal de proposition** : les joueurs ont-ils tous un compte Discord sur le serveur FAM ? Si non, faut-il le formulaire externe (canal C, donnée chez un tiers) ?
2. **Assistante** : qui traite les propositions (Irène lit-elle `#propositions` via le bot) et sous quelle forme ?
3. **Mise à jour automatique** : tâche planifiée à l'ouverture de session, ou seulement à l'ouverture de l'interface ?
4. **RAM** : les préréglages 4/6/10 Go sont-ils les bons pour les joueurs ? Un test réel est nécessaire avant de les figer.
5. **Java** : le profil utilise le Java du launcher (Java 21 inclus). Si un joueur a un autre Java, `-XX:+ZGenerational` pourrait poser problème à terme (JEP 490) ; à surveiller.
