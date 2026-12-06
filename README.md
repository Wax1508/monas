# MONAS

Pilotage des marchés de travaux en lots, de la maîtrise d'œuvre à la réception :
**M**ontage · **O**ffres · **N**égociations · **A**ttribution · **S**uivi de chantier (dont réception / AOR).

Application en ligne : https://wax1508.github.io/monas/

## Fonctionnement

- **Comptes** : maîtrise d'œuvre, entreprises et maître d'ouvrage se connectent par email et mot de passe.
  Le rôle est déduit de l'adresse : équipe MOE (Paramètres), annuaire des entreprises, accès MOA de la fiche projet.
- **Données** partagées dans une base Supabase, avec des règles d'accès côté serveur :
  une entreprise ne voit que ses consultations (sans l'estimation), ses offres et ses chantiers.
- **Emails réels** via Brevo : invitations, relances automatiques, accusés de réception, notifications, comptes rendus.
- **Fichiers** (pièces du DCE, offres, situations, DOE) stockés dans Supabase Storage, téléchargés par lien temporaire.

## Installation

Voir **[INSTALLATION.md](INSTALLATION.md)** (environ 30 minutes, sans rien installer sur votre ordinateur).

## Organisation du dépôt

| Fichier | Rôle |
|---|---|
| `index.html` | l'application (interface et logique) |
| `config.js` | adresse du projet Supabase et clé publique |
| `supabase/schema.sql` | base de données, droits d'accès, emails et relances automatiques |
| `vendor/supabase.js` | bibliothèque cliente Supabase (v2.120.0, licence MIT) |
