# Progression

## T0540 : trouver et proposer des mods, icône du raccourci (2027-01-02)

- Fait : `mmi.ico` copié chez le joueur et mis sur `MMI.lnk` (raccourci existant compris) ; onglet « Trouver des mods » (Modrinth ou CurseForge, version lue dans `modpack.json`, NeoForge, « Voir plus », « Page », « Proposer » ou « Déjà installé ») ; envoi au webhook Discord ; pseudo mémorisé dans `%APPDATA%\mmi-interface.json`.
- Bot modifié ensuite par le chef (`docs/local/T0540_bot.py --appliquer`, `test_bot_propositions.py` et `test_bot_mc.py` OK). Reste à relancer le bot : l'étape 2 ci-dessous se réduit à ça.
- **PowerShell non exécuté** : ni la fenêtre, ni les tests. Relecture, XAML bien formé et noms de contrôles cohérents seulement.
- Étapes pour l'utilisateur :
  1. Lancer `tests\tester.bat`, puis `MMI.bat` (onglet « Trouver des mods »).
  2. Appliquer le bot : `python docs\local\T0540_bot.py --appliquer` (reteste avant d'écrire), puis relancer le bot.
  3. Discord : créer un webhook dans le salon des propositions ; le bot doit pouvoir y lire et écrire.
  4. Facultatif : demander une clé sur console.curseforge.com.
  5. Compléter `mmi_serveur.txt` (1re ligne = adresse), puis le donner aux joueurs en privé, à côté de `MMI.bat` :
     `discord_webhook=<URL du webhook>` et `curseforge_cle=<clé>`
  6. Publier quand les tests passent (`mmi.ico` n'est pas encore suivi par git ; `publish.bat` l'ajoute).
- Limites : le webhook et la clé sont lisibles par chaque joueur qui reçoit le fichier (en cas d'abus, supprimer le webhook et en créer un autre ; vérifier que les conditions CurseForge permettent de partager la clé). Le pseudo est déclaré, non vérifié. Bot éteint : le message reste dans le salon, mais la proposition n'est pas enregistrée. Doublon : ignoré par le bot, le joueur voit quand même « envoyé ».
- Choix : « Déjà installé » compare les noms sans crochets ni ponctuation (plus l'identifiant Modrinth s'il est connu) ; un mod nommé autrement sur Modrinth peut rester proposable. Les tests comptent maintenant les mods dans `modpack.json` au lieu du 261 fixe (le pack en a 262).

## T0539 : distribution et mise à jour de l'interface (2027-01-02)

- Fait : `setup.ps1` copie `MMI-Interface.ps1`, `MMI.bat`, `mods_infos.json`, `mmi_serveur.txt` (+ `modpack.json`, sinon la fenêtre ne s'ouvre pas ou liste des mods périmée) dans le dossier du joueur et crée `MMI.lnk` sur le Bureau ; `mmi_serveur.txt` local remplacé seulement par une adresse non vide ; la fenêtre propose de se rouvrir si elle a été remplacée ; `MMI.bat` finit sur `& exit /b` (remplaçable pendant qu'il tourne) ; `tests/test_setup.ps1` appelé par `tests/tester.bat` ; `tests/sortie/` ignoré par git.
- Choix : rien n'est copié si le dossier de destination contient `.git` (PC de l'hôte). Joueur encore sur l'ancien `setup.ps1` : le dossier est retrouvé via la ligne de commande du processus parent (non testé ; au pire copie au lancement suivant).
- **Non exécuté** (PowerShell refusé) : tests, `setup.ps1`, analyse syntaxique. Relecture seule. À lancer : `tests\tester.bat`.
- Publication : `publish.bat` fait `git add -A`, donc les fichiers ci-dessus partent, **y compris `mmi_serveur.txt` qui contient l'adresse IP publique du serveur** (dépôt GitHub téléchargeable par tous). Non tranché.

## T0537 : fenêtre WPF violette, mise à jour à l'ouverture, bouton Jouer (2027-01-02)

- Fait : `MMI-Interface.ps1` passé de WinForms à WPF (onglets Jouer / Mes mods / Réglages, style de la maquette, logique conservée) ; case « mise à jour à l'ouverture » (cochée par défaut, mémorisée dans `%APPDATA%\mmi-interface.json`) + bouton « Installer / mettre à jour » ; bouton « Jouer » (profil MMI en `lastUsed`, version dérivée `mmi-serveur` avec `--quickPlayMultiplayer`, launcher ouvert) ; `mmi_serveur.txt` (commentaire seul, adresse à remplir) ; `tests/test_interface.ps1` mis à jour ; `tests/tester.bat`.
- **Non exécuté** : ni la fenêtre, ni les tests, ni `setup.ps1`, ni l'analyse syntaxique PowerShell (powershell refusé). Seuls contrôles : relecture, XAML bien formé, noms `x:Name` cohérents, BOM. À lancer : double-clic sur `tests\tester.bat`, puis `MMI.bat`.
- **À vérifier sur PC** : que le launcher officiel accepte `mmi-serveur` (héritage à deux niveaux : mmi-serveur → NeoForge → 1.21.1) et que la connexion directe fonctionne ; ouverture du launcher ; affichage des emojis (WPF les affiche en noir et blanc).
- `setup.ps1` (non modifié) : réécrit `lastVersionId` à chaque mise à jour, donc « Jouer » le repose à chaque clic (lancer depuis le launcher après une mise à jour = sans connexion directe). La nouvelle version arrive par un zip GitHub dans `%TEMP%\mmi-setup\pack` ; seuls `setup.ps1`/`setup.bat` sont recopiés localement : `MMI-Interface.ps1`, `modpack.json` et `mmi_serveur.txt` locaux ne se mettent **pas** à jour (la liste des mods est relue depuis le zip après une mise à jour). Quand l'adresse sera connue, il faudra redistribuer `mmi_serveur.txt`.
- Choix : sans internet (test de GitHub avant `setup.ps1`), pas de mise à jour, pour éviter qu'il réinstalle un pack local plus vieux. Fermeture de la fenêtre bloquée pendant la mise à jour.
- Attention dans le dépôt de l'hôte : ouvrir la fenêtre lance `setup.ps1`, qui peut écraser un `setup.ps1`/`setup.bat` local modifié par la version GitHub (décocher la case).
- T0536 (habillage WPF, en parallèle) vise le même fichier : à ne pas fusionner par-dessus sans relire.

## T0535 : interface MMI, liste des mods et réglages RAM/Java (2027-01-02)

- Fait : `MMI-Interface.ps1` (fenêtre WinForms, 2 onglets : « Mes mods » avec recherche sans accents/casse, compteur, description, bouton « Ouvrir la page » ; « Mémoire et Java » avec 4 choix RAM, avertissement, options ZGC, remise aux réglages recommandés). `MMI.bat` (lanceur). `mods_infos.json` à la racine (copie de `docs/local/liste_mods/mods_infos.json` : nom du fichier + description, 253 entrées non vides, non traduites). `tests/test_interface.ps1` + `tests/fixtures/launcher_profiles_exemple.json`.
- Choix pris : RAM « Automatique » = mêmes paliers que `setup.ps1` ; écriture dans `javaArgs` du profil `mmi` (`-Xms/-Xmx` + `-XX:+UseZGC -XX:+ZGenerational`, les options AlwaysPreTouch/DisableExplicitGC/ParallelRefProcEnabled sont retirées, comme décidé dans INTERFACE.md) ; refus si launcher ou `javaw` avec `modpacks\MMI` ouvert ; sauvegarde `.mmi-backup` avant écriture.
- Hors périmètre (non fait, pas de bouton) : installation/mise à jour, tâche planifiée, proposition de mod, ligne « mods ajoutés à la main ».
- Vérifié : rien. Le test `tests/test_interface.ps1` n'a pas pu être lancé (refus de la commande `powershell -File`, hors liste autorisée) ; l'analyse syntaxique non plus. À lancer : `powershell -NoProfile -ExecutionPolicy Bypass -File tests\test_interface.ps1`.
- Non fait : test réel sur PC (Minecraft fermé/ouvert), effet des options Java.
- Note : le dossier `tests\sortie\` est généré par le test (copies du profil) ; à ignorer dans git si besoin.

## T0534 : plan et maquette de l'interface joueurs (2027-01-02)

- Fait : `docs/INTERFACE.md` (choix technique, 4 fonctions, canal de proposition, étapes, questions ouvertes) et `docs/maquette.html` (4 écrans, données d'exemple).
- Vérifié : balises HTML de la maquette équilibrées. Aucun script existant modifié ; `setup.ps1`, `export.ps1`, `publish.bat` non lancés.
- Non fait : aucun code d'application ; test réel de la RAM et des options Java sur un PC (non vérifié).
- Décisions prises (à confirmer) : PowerShell + WinForms ; canal de proposition = Discord (texte à coller, commande `/proposer` à créer dans DiscordBot) ; options Java retenues = `-XX:+UseZGC -XX:+ZGenerational` seules.
- Point à corriger plus tard : `setup.ps1` ne détecte pas `javaw.exe` (jeu en cours).
- Questions ouvertes : voir section 4 de `docs/INTERFACE.md`.
