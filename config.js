// Connexion à la base Supabase de MONAS.
// Ces deux valeurs sont publiques par conception (la sécurité repose sur les règles d'accès de la base).
// Supabase > Project Settings > API : « Project URL » et clé « anon public » (ou « publishable »).
window.MONAS_CONFIG = {
  url: '',
  anonKey: ''
};
