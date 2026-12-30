# Nouveautés de Parker

Une section par version. La section de la version publiée devient le début des notes de la release
et le texte affiché dans la fenêtre de mise à jour de l'app.
Écrire des phrases courtes, une par ligne, commençant par « - », sans gras, titres ni liens.

## 2.41
- Vidéo : l'export n'échoue plus avec « le format du fichier n'est pas correct ». Le son commence souvent un peu avant la première image de l'écran, et ce petit trou faisait refuser toute la vidéo. La première image couvre maintenant le début, et la dernière reste affichée si le son dure plus longtemps (Mac).

## 2.40
- Montage : nouvelle fenêtre, avec l'aperçu, les réglages à droite et une timeline à plusieurs pistes (vidéo, zoom, scène, formes, textes) (Mac).
- Montage : fonds derrière la vidéo (fonds Parker, dégradé, couleur, animé, image, bureau), avec marge, coins arrondis, ombre, bordure, encoche et cadre de fenêtre ou de navigateur (Mac).
- Montage : zooms qui suivent la souris tout seuls ou restent à l'endroit choisi, avec flou de mouvement. Un bouton les crée à partir des clics (Mac).
- Montage : scènes pour passer en caméra seule, écran partagé, flottant ou caméra masquée, avec transitions (Mac).
- Montage : recadrage et formats 16:9, 9:16, 1:1, 4:3 et 4:5 (Mac).
- Montage : formes sur la vidéo (rectangle, ellipse, flèche, texte) et flou pour cacher une information (Mac).
- Montage : vitesse de chaque clip, repères, volume, et boutons annuler et rétablir (Mac).
- Montage : transcription et sous-titres faits sur ton Mac, sans rien envoyer. Retirer une phrase retire aussi le passage de la vidéo (Mac).
- Montage : clics et halo de la souris, et raccourcis clavier à l'écran. L'enregistrement des raccourcis est une option, éteinte par défaut, qui ne lit jamais le texte tapé (Mac).
- Montage : préréglages pour réutiliser le même habillage d'une vidéo à l'autre (Mac).
- Les zooms automatiques et les effets de souris marchent sur les vidéos enregistrées à partir de cette version (Mac).

## 2.39
- Vidéo : la fin d'un enregistrement ne peut plus rester bloquée. Chaque étape a une limite de temps, et la préparation s'arrête avec une raison claire au lieu d'attendre indéfiniment (Mac).
- Vidéo : la carte apparaît dès « Stop » et dit où on en est : finalisation de l'enregistrement, puis préparation avec le pourcentage et une barre, puis « Prête » avec la durée, la définition et le poids du fichier (Mac).
- Vidéo : si la préparation échoue, la vidéo d'origine est utilisée automatiquement, et la carte explique pourquoi (disque plein, permission, fichier illisible…) (Mac).
- Vidéo : nouveau bouton d'export sur la carte, sans passer par le montage : copier, enregistrer sous (MP4), exporter en GIF, partager, afficher dans le Finder. Une action demandée pendant la préparation se fait toute seule dès que la vidéo est prête (Mac).
- Montage : en cas d'échec, une fenêtre explique la raison et propose de réessayer ou d'utiliser la vidéo d'origine (Mac).
- GIF : les messages d'échec disent pourquoi, et l'enregistrement est toujours gardé en MP4 (Mac).

## 2.38
- Stabilité : l'écran assombri de sélection (zone, fenêtre, pipette) ne peut plus rester bloqué. Refaire un raccourci pendant une sélection ferme proprement la précédente au lieu de laisser un calque impossible à fermer, Échap fonctionne même quand une autre app a le clavier, et le calque se ferme tout seul si un écran est branché ou débranché (Mac).
- Plusieurs écrans : la sélection s'affiche sur tous les écrans à la fois, on peut encadrer une zone ou choisir une fenêtre sur n'importe lequel, et cliquer sur un autre écran ne fait plus perdre la main (Mac).
- Réactivité : les captures se font en arrière-plan, l'app ne se fige plus quand macOS met du temps à fournir l'image de l'écran (Mac).
- Tout-en-un : la barre répond dès le premier clic et à Échap, même quand Parker n'est pas au premier plan (Mac).

## 2.37
- Capture de zone : l'image enregistrée est celle de l'écran au moment du raccourci (celle affichée figée pendant la sélection), et non plus celle du moment où tu relâches la souris. Pratique sur une vidéo qui tourne. Même chose pour la reconnaissance de texte (Mac).

## 2.36
- Historique : « Ouvrir » (et le double-clic) ouvre maintenant les images dans l'éditeur Parker pour annoter, recadrer, etc. Les vidéos et GIF s'ouvrent toujours dans leur app habituelle. Le clic droit propose aussi « Ouvrir avec l'app par défaut » (Mac).

## 2.35
- Sécurité : les mises à jour automatiques sont maintenant signées. Parker n'installe plus qu'une version signée avec la clé de Parker, et refuse toute archive modifiée ou publiée par quelqu'un d'autre (Mac et Windows).
- Sécurité : l'app Mac est protégée contre l'injection de code (runtime renforcé). Un autre programme ne peut plus profiter des autorisations de Parker (écran, caméra, micro).
- Sécurité : les mises à jour ne viennent que de la page officielle de Parker sur GitHub, et le script d'installation vérifie aussi la signature.
- Mac : après un crash ou un arrêt forcé, les raccourcis de capture d'Apple sont bien rétablis.
- Windows : l'installeur ne ferme plus d'autres apps dont le nom commence par « Parker », et un fichier de réglages illisible ne vide plus l'historique.
- Windows : les outils système (Explorateur, cmd) et les DLL Windows sont toujours pris dans le dossier système.

## 2.34
- macOS 27 : avec les raccourcis ⌘ + Maj, Parker coupe aussi ⌘⇧6 (Visual Intelligence de Siri) tant qu'il est ouvert, pour que la capture défilante ne se lance plus en même temps. Le raccourci d'Apple revient quand Parker quitte (Mac).

## 2.33
- Nouveau raccourci : Maj + ta touche Parker (⌃ ou ⌘) + 2 copie le chemin complet de la dernière capture d'écran, prêt à coller. Aussi dans le menu de Parker (Mac).
- Même raccourci sur Windows : Ctrl+Maj+2.

## 2.32
- Montage : la qualité d'export est désormais 1440p par défaut, cochée dans le menu « Qualité » (Mac).
- Les choix du menu « Qualité » ne sont plus grisés : si la vidéo enregistrée est plus petite, elle garde simplement sa taille (Mac).

## 2.31
- Nouvelle fin d'enregistrement : une vignette vidéo apparaît avec un aperçu qui tourne en boucle, la durée, « Copier » et « Modifier ». La vidéo finale se prépare pendant ce temps (Mac).
- Fenêtre de montage refaite : nom de la vidéo modifiable en haut, « Annuler » (⌘Z), menu « Qualité » (1080p, 1440p ou 4K) et menu « Exporter » (copier, enregistrer en MP4, GIF, partager, Finder) (Mac).
- Les modifications s'appliquent toutes seules, plus de bouton « Enregistrer » (Mac).
- Au survol de la bulle caméra, une petite barre permet de choisir sa taille (S, M, L) ou de la masquer (Mac).
- « Supprimer » et « Couper ici » (⌘B) apparaissent au-dessus de la frise, au bon moment (Mac).

## 2.30
- Nouveau réglage « Qualité vidéo » (Réglages > Capture > Enregistrement vidéo) : Full HD (1080p), QHD (1440p) ou Maximum (4K). Par défaut, 1440p : la vidéo reste nette, le fichier est plus léger et la finalisation du montage bien plus rapide (Mac).

## 2.29
- Finalisation de la vidéo plus rapide : l'encodeur matériel du Mac est réglé pour la vitesse, au débit de l'enregistrement d'origine, et la bulle caméra n'est plus calculée sur toute l'image mais seulement sur sa zone. Caméra masquée : la vidéo est copiée sans réencodage, quasi instantané (Mac).
- Un pourcentage indique l'avancement de la finalisation (Mac).
- Fenêtre de montage : les boutons réagissent dès le premier clic, même quand la fenêtre s'ouvre derrière l'app active. Pendant la finalisation, Copier, Partager et Finder ne sont plus grisés : l'action part dès que la vidéo est prête (Mac).

## 2.28
- Correction (vérifiée par un test automatique) : la caméra apparaît enfin dans la fenêtre de montage et dans la vidéo finale. Le fichier caméra était fermé trop tôt pendant le montage, donc ses images ne pouvaient pas être ajoutées. Les enregistrements faits avec les versions précédentes retrouvent aussi leur caméra (Mac).

## 2.27
- Correction : la caméra disparaissait dans la fenêtre de montage. Ses images sont maintenant calées sur l'horloge de l'ordinateur au lieu de celle de l'enregistrement d'écran, et le montage les retrouve même quand elles étaient décalées (Mac).

## 2.26
- Enregistrement plein écran : avec plusieurs écrans, un bouton écran dans la barre permet de choisir lequel enregistrer. La barre et la bulle caméra se déplacent sur l'écran choisi, et Parker s'en souvient pour la prochaine fois (Mac).
- Barre d'enregistrement (plein écran et zone) : nouvelle tuile « Son de l'ordi » avec un interrupteur On/Off, à côté de Caméra et Micro, pour enregistrer ou non le son de l'ordinateur (Mac).

## 2.25
- Statistiques anonymes : une fois par jour, Parker télécharge un fichier texte vide de la dernière release, compté par GitHub. Rien n'est envoyé, aucun identifiant, aucune capture. Option « Partager des statistiques anonymes » dans les réglages pour le désactiver.

## 2.24
- Les menus déroulants, pop-ups, popovers et infobulles restent ouverts pendant la capture : avant, Parker passait au premier plan au moment de la capture, et macOS fermait alors tout. Les captures de zone, de fenêtre, de défilement et la pipette les gardent à l'écran (Mac).
- Capture de fenêtre : le menu ou le pop-up ouvert au-dessus de la fenêtre est capturé avec elle (Mac).

## 2.23
- Auto-scroll à pas égaux : la page défile d'une distance fixe, Parker attend qu'elle soit immobile (défilement fluide, fondus), prend une image et la place à la distance connue. La comparaison d'images ne sert plus qu'à affiner la position, elle ne peut plus bloquer la capture (Mac).
- Plus d'alerte « Trop rapide » : les pages avec parallaxe, animations ou vidéo dans le hero ne coupent plus la capture (Mac).

## 2.22
- Capture défilante : chaque ligne de la page est prise au dernier moment où elle est visible, comme sur CleanShot X. Les éléments qui apparaissent en fondu au défilement sont capturés une fois affichés, au lieu de rester blancs ou transparents (Mac).
- Les éléments fixes à l'écran (bulle de chat, boutons flottants) ne se répètent plus en bandes tout le long de la capture. Ils n'apparaissent qu'une fois, en bas, comme sur l'écran (Mac).

## 2.21
- Auto-scroll refait sur le modèle de CleanShot X : la page défile en continu par petits pas réguliers, et les images sont raccordées au fur et à mesure. C'est plus rapide et plus fluide, sans les grands sauts qui faisaient perdre le fil (Mac).
- La vitesse s'adapte toute seule : l'auto-scroll accélère quand tout se raccorde bien, ralentit et remonte un peu quand une page charge du contenu en route, puis s'arrête de lui-même en bas de la page (Mac).

## 2.20
- Capture défilante : plus de faux « Trop rapide » sur les pages qui bougent toutes seules (animation, vidéo, carrousel, curseur qui clignote). Ces zones ne bloquent plus le raccord des images.
- Auto-scroll : si la page ne réagit pas au défilement façon trackpad, Parker essaie le défilement façon molette. Si rien ne bouge, il te le dit et te laisse défiler à la main au lieu d'arrêter la capture (Mac).

## 2.19
- Correction : la caméra n'apparaissait pas dans la fenêtre de montage. Elle est de nouveau visible, et les enregistrements faits avec la 2.18 la retrouvent aussi (Mac).
- Montage : coupe au milieu de la vidéo. Place la tête de lecture, clique sur « Couper ici » (⌘B), sélectionne le passage dans la bande puis « Supprimer le passage » (ou Suppr). Les coupes se déplacent à la souris pour réajuster, et un passage supprimé peut être remis (Mac).

## 2.18
- Fenêtre de montage à la fin de chaque enregistrement d'écran : lecture, coupe du début et de la fin avec les poignées jaunes, puis Copier, Partager, Finder ou Enregistrer (Mac).
- La bulle caméra est maintenant enregistrée à part : dans la fenêtre de montage, glisse-la pour la déplacer, change sa taille ou masque-la, même après l'enregistrement (Mac).

## 2.17
- Enregistrement d'écran : après avoir choisi la zone, une nouvelle barre affiche un gros bouton Démarrer, une tuile Caméra et une tuile Micro avec un interrupteur On/Off. La bulle sert d'aperçu caméra, la tuile Micro se remplit quand il t'entend, et un clic sur une tuile permet de changer d'appareil. Le bouton haut-parleur active ou coupe le son du Mac (Mac).
- Le micro est enfin enregistré dans la vidéo, mélangé au son du Mac sur une seule piste, lisible partout (Mac, macOS 15 ou plus récent).

## 2.16
- Éditeur : la suite de lettres en bas à droite est remplacée par une aide claire. Survole un outil pour voir sa touche de raccourci, ou survole l'aide pour la liste complète (Mac).

## 2.15
- La vignette flottante en bas de l'écran s'attrape partout, même sur ses boutons : glisse-la dans une conversation, un mail, Figma ou le Finder (Mac).

## 2.14
- Correction : une capture pouvait faire changer de bureau (Spaces) et laisser l'écran bloqué entre deux bureaux. Parker ne change plus jamais de bureau pendant une capture (Mac).

## 2.13
- Historique : la fenêtre apparaît en bas de l'écran principal en glissant vers le haut, et la molette ou le trackpad fait défiler les captures (Mac).

## 2.12
- Nouvelle fenêtre d'historique (Maj + touche du profil + H) : la capture sélectionnée en grand avec son app, sa date, son format et sa taille, les boutons Ouvrir, Copier et Partager, et la pellicule des 20 dernières captures (Mac).

## 2.11
- Avec la bulle caméra, l'enregistrement ne démarre plus tout seul : place ta caméra, puis clique sur Démarrer (ou Entrée).
- Capture défilante : l'auto-scroll ne ramène plus la souris au centre. Sortir la souris de la zone met l'auto-scroll en pause, il reprend quand elle revient.

## 2.10
- Bulle caméra dans les enregistrements d'écran : ta webcam dans un rond, que tu peux déplacer et agrandir (double-clic). Bouton caméra ou touche C pendant l'enregistrement (Mac).

## 2.9
- La fenêtre de mise à jour affiche enfin la liste des nouveautés, lisible, au lieu du texte brut de la page de téléchargement.

## 2.8
- Les captures ne sont plus enregistrées sur le bureau par défaut : elles vont dans le presse-papiers et l'historique (20 dernières).
- Nouvelle option « Enregistrer dans un dossier » dans les réglages, pour garder chaque capture en fichier.
- Clic droit dans l'historique : « Enregistrer sous… » (Mac).

## 2.7
- Enregistrer une zone : le voile et le cadre sont bien placés sur un écran secondaire, par exemple un ultra-wide (Mac).
- Capture défilante : l'auto-scroll attend que la page ait fini de bouger et se rattrape tout seul s'il va trop loin.

## 2.6
- Historique des 20 dernières captures avec Maj + touche du profil + H (Mac).
- Avec le profil Cmd+Shift, les raccourcis de capture d'Apple sont coupés tant que Parker tourne (Mac).

## 2.5
- Fichiers de téléchargement renommés : un installeur par système, les fichiers .zip servent à la mise à jour automatique.
