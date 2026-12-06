# Installer MONAS (version réelle)

Durée : environ 30 minutes. Tout se fait dans le navigateur, sans rien installer sur votre ordinateur.

MONAS utilise trois services gratuits :

| Service | Rôle |
|---|---|
| **GitHub Pages** | héberge l'application (déjà en place : https://wax1508.github.io/monas/) |
| **Supabase** | base de données, comptes utilisateurs, fichiers |
| **Brevo** | envoi des emails (invitations, relances, notifications, confirmations de compte) |

> Ne collez jamais une clé secrète ou un mot de passe dans une conversation ou dans GitHub.
> Seules l'adresse du projet Supabase et sa clé « anon / publishable » vont dans `config.js` : elles sont publiques par conception.

---

## Étape 1 — Créer le projet Supabase

1. Sur https://supabase.com, créez un compte puis **New project**.
2. Nom : `monas`. Région : **Europe (Paris ou Frankfurt)**. Choisissez un mot de passe de base de données et conservez-le.
3. Attendez que le projet soit prêt (1 à 2 minutes).

## Étape 2 — Installer la base de données

1. Dans Supabase : menu de gauche **SQL Editor**, puis **New query**.
2. Ouvrez le fichier https://github.com/Wax1508/monas/blob/main/supabase/schema.sql, cliquez sur l'icône **Copy raw file**, collez tout dans l'éditeur.
3. Cliquez sur **Run**. Le résultat doit afficher **« MONAS : installation terminée »**.

Le script peut être relancé sans risque à chaque mise à jour de MONAS.

> S'il affiche une remarque sur `pg_net` ou `pg_cron` : allez dans **Database → Extensions**, activez **pg_net** et **pg_cron**, puis relancez le script.

## Étape 3 — Préparer Brevo

1. Sur https://www.brevo.com, créez un compte gratuit (300 emails par jour).
2. **Expéditeur** : menu **Expéditeurs, domaines et IP dédiées → Expéditeurs → Ajouter un expéditeur**. Saisissez l'adresse qui enverra les emails et validez-la avec le code reçu.
   *Conseil : une adresse sur votre propre nom de domaine (ex. `contact@votre-agence.fr`) arrive beaucoup mieux qu'une adresse Gmail, que les messageries classent souvent en spam lorsqu'elle est envoyée par un service tiers.*
3. Menu **SMTP et API** (en haut à droite, sous votre nom) :
   - onglet **SMTP** : notez le **serveur** (`smtp-relay.brevo.com`), le **port** (`587`) et l'**identifiant**, puis **Générer une nouvelle clé SMTP** et copiez-la ;
   - onglet **Clés API** : **Générer une nouvelle clé API**, nommez-la `monas` et copiez-la.

## Étape 4 — Brancher Brevo sur Supabase

**a) Emails de compte (confirmation d'inscription, mot de passe oublié)**

Dans Supabase : **Authentication → Emails → SMTP Settings**, activez **Enable custom SMTP** :

| Champ | Valeur |
|---|---|
| Sender email | l'adresse validée dans Brevo |
| Sender name | `MONAS` |
| Host | `smtp-relay.brevo.com` |
| Port | `587` |
| Username | l'identifiant SMTP Brevo |
| Password | la clé SMTP Brevo |

Enregistrez.

**b) Emails de l'application (invitations, relances, notifications)**

Dans **SQL Editor → New query**, collez la ligne suivante en remplaçant `VOTRE_CLE_API_BREVO` par la clé API copiée à l'étape 3 (elle commence par `xkeysib-`), puis **Run** :

```sql
select vault.create_secret('VOTRE_CLE_API_BREVO', 'brevo_api_key');
```

La clé est chiffrée dans Supabase. Vous pouvez ensuite effacer la requête de l'éditeur.

## Étape 5 — Réglages de connexion

Dans Supabase :

1. **Authentication → Sign In / Providers → Email** : vérifiez que **Enable Email provider** et **Confirm email** sont activés.
   La confirmation est indispensable : c'est elle qui garantit qu'une entreprise ne peut accéder qu'avec sa vraie adresse email.
2. **Authentication → URL Configuration** :
   - **Site URL** : `https://wax1508.github.io/monas/`
   - **Redirect URLs** : ajoutez `https://wax1508.github.io/monas/`
3. *(Facultatif)* **Authentication → Emails → Templates** : traduisez les emails « Confirm signup » et « Reset password » (modèles français en bas de ce guide).

## Étape 6 — Relier l'application à Supabase

1. Dans Supabase : **Project Settings → API Keys** (ou **Data API**). Repérez :
   - **Project URL** (ex. `https://abcdefgh.supabase.co`) ;
   - la clé **anon public** (ou **publishable**, commence par `sb_publishable_`).
   N'utilisez **jamais** la clé `service_role` / `secret`.
2. Sur GitHub, ouvrez https://github.com/Wax1508/monas/edit/main/config.js, collez les deux valeurs entre les guillemets, puis **Commit changes**.
   Vous pouvez aussi m'envoyer ces deux valeurs (elles sont publiques) et je fais la modification.
3. Une à deux minutes plus tard, l'application en ligne est reliée à votre base.

## Étape 7 — Premiers pas

1. Ouvrez https://wax1508.github.io/monas/ → **Créer un compte** avec votre adresse, confirmez via l'email reçu, connectez-vous.
   **Le premier compte créé devient administrateur de la maîtrise d'œuvre.**
2. **Paramètres** : saisissez l'adresse d'expédition (celle validée dans Brevo), puis **M'envoyer un email de test**. Le tableau « Emails envoyés » doit afficher « envoyé » après une minute.
3. **Annuaire entreprises** : ajoutez une entreprise avec une **deuxième adresse email que vous possédez**.
4. **Projets et lots** : créez un projet. Pour tester l'accès maître d'ouvrage, indiquez une troisième adresse dans « Accès en lecture du maître d'ouvrage ».
5. **M — Montage** : créez le bordereau, déposez vos pièces (CCTP, CCAP, plans…) et **validez-les** (seules les pièces validées sont transmises).
6. **O — Offres** : lancez la consultation. L'entreprise reçoit l'invitation par email.
7. Dans une fenêtre de navigation privée, créez le compte de l'entreprise **avec l'adresse invitée** : elle voit sa consultation, télécharge le dossier, saisit ses prix (ou importe le modèle Excel), joint ses pièces et dépose son offre.
8. Revenez en maîtrise d'œuvre : l'offre apparaît en **N — Négociations**, puis poursuivez avec **A — Attribution** et **S — Suivi de chantier**.

## Fonctionnement des accès

| Qui | Comment le compte est reconnu | Ce qu'il voit |
|---|---|---|
| Maîtrise d'œuvre | adresse présente dans **Paramètres → Équipe** | tout, en modification |
| Entreprise | même adresse email que dans l'**Annuaire** | uniquement ses consultations, ses offres et ses chantiers ; jamais l'estimation ni les autres entreprises |
| Maître d'ouvrage | adresse indiquée dans la fiche projet | les projets autorisés, en lecture (et le suivi des marchés publics) |

Les relances automatiques (J-7, J-3, J-1, jour J) partent toutes les heures pour les entreprises qui n'ont pas déposé d'offre.

## En cas de problème

| Symptôme | Vérification |
|---|---|
| « Configuration requise » à l'ouverture | `config.js` n'est pas rempli (étape 6) |
| Pas d'email de confirmation de compte | SMTP Supabase (étape 4a), dossier spam |
| Emails de l'application en « erreur » | **Paramètres → Emails envoyés** : le message d'erreur indique la cause (clé API absente, expéditeur non validé…) |
| Une entreprise voit « Compte en attente » | son adresse de connexion doit être exactement celle de l'annuaire |
| Lien de confirmation qui ouvre une page vide | Site URL et Redirect URLs (étape 5) |

---

## Modèles d'emails en français (facultatif)

**Confirm signup** — Objet : `Confirmez votre compte MONAS`

```html
<p>Bonjour,</p>
<p>Pour activer votre compte MONAS, cliquez sur le lien ci-dessous :</p>
<p><a href="{{ .ConfirmationURL }}">Confirmer mon adresse email</a></p>
<p>Si vous n'êtes pas à l'origine de cette demande, ignorez ce message.</p>
```

**Reset password** — Objet : `Réinitialisation de votre mot de passe MONAS`

```html
<p>Bonjour,</p>
<p>Pour choisir un nouveau mot de passe, cliquez sur le lien ci-dessous :</p>
<p><a href="{{ .ConfirmationURL }}">Choisir un nouveau mot de passe</a></p>
<p>Si vous n'êtes pas à l'origine de cette demande, ignorez ce message.</p>
```
