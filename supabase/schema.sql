-- =====================================================================
-- MONAS — schéma de la base Supabase
-- À copier-coller en entier dans Supabase > SQL Editor > New query > Run.
-- Le script peut être ré-exécuté sans perte de données (mise à jour).
-- =====================================================================

-- ---------- extensions (envoi d'emails et tâches planifiées) ----------
do $$ begin create extension if not exists pg_net with schema extensions; exception when others then raise notice 'pg_net : %', sqlerrm; end $$;
do $$ begin create extension if not exists pg_cron; exception when others then raise notice 'pg_cron : %', sqlerrm; end $$;

-- ---------- tables ----------
create table if not exists public.config(
  cle text primary key,
  valeur text
);

create table if not exists public.membres(            -- comptes de la maîtrise d'œuvre
  email text primary key,
  role text not null default 'moe' check (role in ('moe')),
  ajoute_le timestamptz not null default now()
);

create table if not exists public.profiles(
  id uuid primary key references auth.users(id) on delete cascade,
  email text not null,
  role text not null default 'aucun' check (role in ('moe','moa','ent','aucun')),
  entreprise_id text,
  created_at timestamptz not null default now()
);

-- Toutes les données métier : une ligne par enregistrement (projet, lot, bordereau, offre…).
create table if not exists public.records(
  coll text not null,             -- collection : projects, lots, offres…
  id text not null,
  project_id text,                -- projet de rattachement (droits d'accès)
  data jsonb not null,
  updated_at timestamptz not null default now(),
  updated_by uuid,
  primary key (coll, id)
);
create index if not exists records_project_idx on public.records(project_id);

create table if not exists public.outbox(             -- emails envoyés par l'application
  id bigserial primary key,
  to_email text not null,
  to_name text,
  subject text not null,
  html text not null,
  kind text,
  project_id text,
  created_at timestamptz not null default now(),
  created_by uuid,
  request_id bigint,
  status text not null default 'en attente',
  error text,
  sent_at timestamptz
);

-- ---------- fonctions utilitaires ----------
create or replace function public.now_ms() returns bigint language sql stable
as $$ select (extract(epoch from now())*1000)::bigint $$;

create or replace function public.my_email() returns text language sql stable security definer set search_path = public
as $$ select lower(email) from auth.users where id = auth.uid() $$;

create or replace function public.my_role() returns text language sql stable security definer set search_path = public
as $$ select coalesce((select role from public.profiles where id = auth.uid()), 'aucun') $$;

create or replace function public.is_moe() returns boolean language sql stable security definer set search_path = public
as $$ select public.my_role() = 'moe' $$;

create or replace function public.my_ent() returns text language sql stable security definer set search_path = public
as $$ select entreprise_id from public.profiles where id = auth.uid() and role = 'ent' $$;

create or replace function public.moa_projects() returns setof text language sql stable security definer set search_path = public
as $$
  select r.id from public.records r
  where r.coll = 'projects'
    and exists (select 1 from jsonb_array_elements_text(coalesce(r.data->'acces_moa','[]'::jsonb)) e
                where lower(trim(e)) = public.my_email())
$$;

create or replace function public.ent_projects() returns setof text language sql stable security definer set search_path = public
as $$
  select distinct c.project_id from public.records c, jsonb_array_elements(coalesce(c.data->'invites','[]'::jsonb)) i
   where c.coll = 'consultations' and i->>'entrepriseId' = public.my_ent()
  union
  select a.project_id from public.records a where a.coll = 'attrib' and a.data->>'retenue' = public.my_ent()
$$;

-- date limite effective d'une entreprise (réouverture exceptionnelle comprise)
create or replace function public.ent_deadline(c jsonb, eid text) returns bigint language sql immutable
as $$
  select greatest((c->>'limite')::bigint,
    coalesce((select max((r->>'limite')::bigint) from jsonb_array_elements(coalesce(c->'reouv','[]'::jsonb)) r where r->>'entrepriseId' = eid), 0))
$$;

create or replace function public.fr_date(ms bigint) returns text language sql stable
as $$ select to_char(to_timestamp(ms/1000.0) at time zone 'Europe/Paris', 'DD/MM/YYYY "à" HH24"h"MI') $$;

create or replace function public.html_esc(t text) returns text language sql immutable
as $$ select replace(replace(replace(replace(coalesce(t,''),'&','&amp;'),'<','&lt;'),'>','&gt;'),'"','&quot;') $$;

-- horodatage des modifications
create or replace function public.records_touch() returns trigger language plpgsql
as $$ begin new.updated_at := now(); new.updated_by := auth.uid(); return new; end $$;
drop trigger if exists records_touch on public.records;
create trigger records_touch before insert or update on public.records for each row execute function public.records_touch();

-- ---------- profil et rôle (appelé à chaque connexion) ----------
create or replace function public.my_profile() returns jsonb language plpgsql security definer set search_path = public
as $$
declare u auth.users; r text := 'aucun'; e text;
begin
  select * into u from auth.users where id = auth.uid();
  if u.id is null then return null; end if;
  insert into public.profiles(id, email) values (u.id, lower(u.email))
    on conflict (id) do update set email = excluded.email;
  if u.email_confirmed_at is not null then
    if not exists (select 1 from public.membres) then
      insert into public.membres(email) values (lower(u.email));   -- le premier compte devient administrateur MOE
    end if;
    if exists (select 1 from public.membres where email = lower(u.email)) then
      r := 'moe';
    else
      select id into e from public.records
       where coll = 'entreprises' and lower(trim(data->>'email')) = lower(u.email)
         and coalesce((data->>'archive')::boolean, false) = false
       limit 1;
      if e is not null then r := 'ent';
      elsif exists (select 1 from public.moa_projects()) then r := 'moa';
      end if;
    end if;
  end if;
  update public.profiles set role = r, entreprise_id = e where id = u.id;
  return (select to_jsonb(p) from public.profiles p where p.id = u.id);
end $$;

create or replace function public.handle_new_user() returns trigger language plpgsql security definer set search_path = public
as $$ begin insert into public.profiles(id, email) values (new.id, lower(new.email)) on conflict do nothing; return new; end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users for each row execute function public.handle_new_user();

-- ---------- emails (Brevo) ----------
create or replace function public.envoyer_email(oid bigint) returns void language plpgsql security definer set search_path = public, extensions
as $$
declare o public.outbox; k text; se text; sn text; rid bigint;
begin
  select * into o from public.outbox where id = oid;
  begin
    select decrypted_secret into k from vault.decrypted_secrets where name = 'brevo_api_key' limit 1;
  exception when others then k := null; end;
  select valeur into se from public.config where cle = 'expediteur_email';
  select valeur into sn from public.config where cle = 'expediteur_nom';
  if k is null or coalesce(se,'') = '' then
    update public.outbox set status = 'erreur',
      error = case when k is null then 'Clé API Brevo absente : voir le guide d''installation, étape 4' else 'Adresse d''expéditeur non renseignée (page Paramètres)' end
    where id = oid;
    return;
  end if;
  select net.http_post(
    url := 'https://api.brevo.com/v3/smtp/email',
    headers := jsonb_build_object('api-key', k, 'content-type', 'application/json', 'accept', 'application/json'),
    body := jsonb_build_object(
      'sender', jsonb_build_object('email', se, 'name', coalesce(nullif(sn,''), 'MONAS')),
      'to', jsonb_build_array(jsonb_build_object('email', o.to_email, 'name', coalesce(nullif(o.to_name,''), o.to_email))),
      'subject', o.subject,
      'htmlContent', o.html),
    timeout_milliseconds := 10000) into rid;
  update public.outbox set request_id = rid, status = 'envoi' where id = oid;
exception when others then
  update public.outbox set status = 'erreur', error = left(sqlerrm, 300) where id = oid;
end $$;

create or replace function public.outbox_after_insert() returns trigger language plpgsql security definer set search_path = public
as $$ begin perform public.envoyer_email(new.id); return new; end $$;
drop trigger if exists outbox_send on public.outbox;
create trigger outbox_send after insert on public.outbox for each row execute function public.outbox_after_insert();

-- mise à jour du statut des envois (tâche planifiée chaque minute)
create or replace function public.emails_suivi() returns void language plpgsql security definer set search_path = public, extensions
as $$
begin
  update public.outbox o set
    status = case when r.status_code between 200 and 299 then 'envoyé' else 'erreur' end,
    error = case when r.status_code between 200 and 299 then null
                 else coalesce(left(r.content, 300), r.error_msg, 'Erreur ' || r.status_code) end,
    sent_at = case when r.status_code between 200 and 299 then now() end
  from net._http_response r
  where o.request_id = r.id and o.status = 'envoi' and (r.status_code is not null or r.error_msg is not null or r.timed_out);
end $$;

-- composition d'un email (usage interne)
create or replace function public._mail(dest text, nom text, sujet text, corps text, pid text, kind text) returns void
language plpgsql security definer set search_path = public
as $$
declare url text;
begin
  if coalesce(trim(dest),'') = '' then return; end if;
  select valeur into url from public.config where cle = 'app_url';
  insert into public.outbox(to_email, to_name, subject, html, kind, project_id, created_by)
  values (trim(dest), nom, sujet,
    '<div style="font-family:Arial,Helvetica,sans-serif;max-width:620px;color:#1c1b17;font-size:15px;line-height:1.5">'
    || '<p style="font-size:22px;font-weight:800;margin:0 0 18px">MON<span style="color:#e0451a">AS</span></p>'
    || replace(public.html_esc(corps), E'\n', '<br>')
    || case when coalesce(url,'') <> '' then '<p style="margin:26px 0"><a href="' || public.html_esc(url) || '" style="background:#e0451a;color:#ffffff;padding:11px 18px;border-radius:7px;text-decoration:none;font-weight:bold">Ouvrir MONAS</a></p>' else '' end
    || '<p style="color:#6a6455;font-size:12px;margin-top:26px">Message envoyé automatiquement par MONAS. Merci de ne pas répondre directement à cet email.</p></div>',
    kind, pid, auth.uid());
end $$;

-- envoi d'un email par la maîtrise d'œuvre depuis l'application
create or replace function public.envoyer_mail(dest text, nom text, sujet text, corps text, pid text, kind text) returns void
language plpgsql security definer set search_path = public
as $$
begin
  if not public.is_moe() then raise exception 'Accès refusé'; end if;
  perform public._mail(dest, nom, sujet, corps, pid, kind);
end $$;

-- email à toute l'équipe de maîtrise d'œuvre
create or replace function public._mail_moe(sujet text, corps text, pid text, kind text) returns void
language plpgsql security definer set search_path = public
as $$ declare m record; begin
  for m in select email from public.membres loop perform public._mail(m.email, null, sujet, corps, pid, kind); end loop;
end $$;

create or replace function public._journal(pid text, usr text, action text) returns void
language plpgsql security definer set search_path = public
as $$
declare jid text := 'j' || replace(gen_random_uuid()::text, '-', '');
begin
  insert into public.records(coll, id, project_id, data)
  values ('journal', jid, pid, jsonb_build_object('id', jid, 'date', public.now_ms(), 'user', usr, 'projectId', pid, 'action', action));
end $$;

-- ---------- relances automatiques (tâche planifiée toutes les heures) ----------
create or replace function public.monas_relances() returns void language plpgsql security definer set search_path = public
as $$
declare
  c record; d jsonb; inv jsonb; i int; j int; t bigint; n bigint := public.now_ms(); dl bigint;
  due int[]; changed boolean; e record; pnom text; lot record;
begin
  for c in select * from public.records where coll = 'consultations' and coalesce(data->>'statut','') <> 'cloturee'
                                          and (data->>'limite')::bigint > n - 30*86400000::bigint loop
    d := c.data; changed := false;
    select data->>'nom' into pnom from public.records where coll = 'projects' and id = c.project_id;
    for i in 0 .. coalesce(jsonb_array_length(d->'invites'),0) - 1 loop
      inv := d->'invites'->i;
      dl := public.ent_deadline(d, inv->>'entrepriseId');
      continue when n >= dl;
      continue when exists (select 1 from public.records o where o.coll = 'offres'
        and o.data->>'consultationId' = c.id and o.data->>'lotId' = inv->>'lotId'
        and o.data->>'entrepriseId' = inv->>'entrepriseId' and o.data->>'statut' = 'deposee');
      due := '{}';
      for j in select x::int from jsonb_array_elements_text(coalesce(d->'relances','[]'::jsonb)) x loop
        t := dl - j*86400000::bigint - case when j = 0 then 6*3600000 else 0 end;
        if n >= t and t >= coalesce((inv->>'envoi')::bigint, 0) and not (coalesce(inv->'relJ','[]'::jsonb) @> to_jsonb(j)) then
          due := due || j;
        end if;
      end loop;
      continue when cardinality(due) = 0;
      select * into e from public.records where coll = 'entreprises' and id = inv->>'entrepriseId';
      select data->>'num' as num, data->>'intitule' as intitule into lot from public.records where coll = 'lots' and id = inv->>'lotId';
      perform public._mail(e.data->>'email', e.data->>'nom', 'Relance — consultation « ' || coalesce(pnom,'') || ' »',
        'Bonjour,' || E'\n\n' || 'Sauf erreur de notre part, nous n''avons pas encore reçu votre offre pour le lot '
        || coalesce(lot.num,'') || ' — ' || coalesce(lot.intitule,'') || ' de l''opération « ' || coalesce(pnom,'') || ' ».'
        || E'\n\n' || 'La date limite de remise des offres est fixée au ' || public.fr_date(dl) || '.'
        || E'\n' || 'Vous pouvez déposer votre offre depuis votre espace MONAS.' || E'\n\n' || 'Cordialement,' || E'\n' || 'La maîtrise d''œuvre',
        c.project_id, 'relance');
      inv := jsonb_set(inv, '{relJ}', coalesce(inv->'relJ','[]'::jsonb) || to_jsonb(due));
      inv := jsonb_set(inv, '{relances}', coalesce(inv->'relances','[]'::jsonb) || to_jsonb(n));
      d := jsonb_set(d, array['invites', i::text], inv); changed := true;
      perform public._journal(c.project_id, 'Système', 'Relance automatique ' ||
        case when (select min(x) from unnest(due) x) = 0 then 'jour J' else 'J-' || (select min(x) from unnest(due) x) end
        || ' envoyée à ' || coalesce(e.data->>'nom','?'));
    end loop;
    if changed then update public.records set data = d where coll = 'consultations' and id = c.id; end if;
  end loop;
end $$;

-- ---------- espace entreprise : lecture ----------
create or replace function public.portal_state() returns jsonb language plpgsql stable security definer set search_path = public
as $$
declare eid text := public.my_ent(); pids text[]; ptit text[]; lots_t text[]; lots_i text[];
begin
  if eid is null then raise exception 'Accès refusé'; end if;
  select coalesce(array_agg(x), '{}') into pids from public.ent_projects() x;
  select coalesce(array_agg(id), '{}'), coalesce(array_agg(distinct project_id), '{}') into lots_t, ptit
    from public.records where coll = 'attrib' and data->>'retenue' = eid;
  select coalesce(array_agg(distinct i->>'lotId'), '{}') into lots_i
    from public.records c, jsonb_array_elements(coalesce(c.data->'invites','[]'::jsonb)) i
   where c.coll = 'consultations' and i->>'entrepriseId' = eid;
  return jsonb_build_object(
    'entreprises', (select coalesce(jsonb_agg(data), '[]') from public.records where coll = 'entreprises' and id = eid),
    'projects', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'nom', data->'nom', 'adresse', data->'adresse', 'moa', data->'moa',
                   'moe', data->'moe', 'resp', data->'resp', 'nature', data->'nature', 'typeMarche', data->'typeMarche', 'phase', data->'phase', 'ech', '[]'::jsonb)), '[]')
                 from public.records where coll = 'projects' and id = any(pids)),
    'lots', (select coalesce(jsonb_agg(data), '[]') from public.records where coll = 'lots' and (id = any(lots_t) or id = any(lots_i))),
    'consultations', (select coalesce(jsonb_agg(
        (c.data - 'invites' - 'reouv' - 'bdx' - 'relances' - 'message')
        || jsonb_build_object(
          'message', coalesce(c.data->'message', '""'),
          'relances', '[]'::jsonb,
          'invites', (select coalesce(jsonb_agg(i), '[]') from jsonb_array_elements(c.data->'invites') i where i->>'entrepriseId' = eid),
          'reouv', (select coalesce(jsonb_agg(r), '[]') from jsonb_array_elements(coalesce(c.data->'reouv','[]'::jsonb)) r where r->>'entrepriseId' = eid),
          'bdx', (select coalesce(jsonb_object_agg(k, (select coalesce(jsonb_agg((l - 'pu') - 'articleId'), '[]') from jsonb_array_elements(v) l)), '{}')
                    from jsonb_each(coalesce(c.data->'bdx','{}'::jsonb)) e(k, v)
                   where k in (select i->>'lotId' from jsonb_array_elements(c.data->'invites') i where i->>'entrepriseId' = eid)))), '[]')
        from public.records c
       where c.coll = 'consultations'
         and exists (select 1 from jsonb_array_elements(coalesce(c.data->'invites','[]'::jsonb)) i where i->>'entrepriseId' = eid)),
    'offres', (select coalesce(jsonb_agg((data - 'adj') - 'annot'), '[]') from public.records where coll = 'offres' and data->>'entrepriseId' = eid),
    'attrib', (select coalesce(jsonb_object_agg(id, jsonb_build_object('retenue', data->'retenue', 'montant', data->'montant', 'finalise', data->'finalise',
                   'notif', data->'notif', 'pieces', coalesce(data->'pieces','{}'::jsonb), 'statuts', jsonb_build_object(eid, data->'statuts'->eid))), '{}')
               from public.records where coll = 'attrib' and data->>'retenue' = eid),
    'avenants', (select coalesce(jsonb_agg(data), '[]') from public.records where coll = 'avenants' and data->>'lotId' = any(lots_t)),
    'situations', (select coalesce(jsonb_agg(data), '[]') from public.records where coll = 'situations' and data->>'entrepriseId' = eid),
    'crs', (select coalesce(jsonb_agg(data), '[]') from public.records where coll = 'crs' and project_id = any(ptit)),
    'actions', (select coalesce(jsonb_agg(data), '[]') from public.records where coll = 'actions' and data->>'resp' = eid),
    'recep', (select coalesce(jsonb_object_agg(id,
                 ((data - 'reserves') - 'doe') - 'rgLib'
                 || jsonb_build_object(
                   'rgLib', '{}'::jsonb,
                   'reserves', (select coalesce(jsonb_agg(r), '[]') from jsonb_array_elements(coalesce(data->'reserves','[]'::jsonb)) r where r->>'entrepriseId' = eid),
                   'doe', (select coalesce(jsonb_object_agg(k, v), '{}') from jsonb_each(coalesce(data->'doe','{}'::jsonb)) e(k, v) where k = any(lots_t)))), '{}')
              from public.records where coll = 'recep' and id = any(ptit))
  );
end $$;

-- ---------- espace entreprise : écritures contrôlées ----------
create or replace function public.ent_offre(cid text, lot text, pu jsonb, docs jsonb, variante text, deposer boolean) returns jsonb
language plpgsql security definer set search_path = public
as $$
declare eid text := public.my_ent(); c public.records; o public.records; dl bigint; oid text; d jsonb; e jsonb; pnom text; lnom text; re boolean;
begin
  if eid is null then raise exception 'Accès refusé'; end if;
  select * into c from public.records where coll = 'consultations' and id = cid;
  if c.id is null or not exists (select 1 from jsonb_array_elements(c.data->'invites') i where i->>'entrepriseId' = eid and i->>'lotId' = lot) then
    raise exception 'Vous n''êtes pas invité à cette consultation';
  end if;
  dl := public.ent_deadline(c.data, eid);
  if public.now_ms() > dl then raise exception 'La date limite de remise des offres est dépassée'; end if;
  oid := 'o_' || cid || '_' || lot || '_' || eid;
  select * into o from public.records where coll = 'offres' and id = oid for update;
  d := coalesce(o.data, jsonb_build_object('id', oid, 'consultationId', cid, 'lotId', lot, 'entrepriseId', eid, 'statut', 'brouillon',
        'date', null, 'pu', '{}'::jsonb, 'adj', '{}'::jsonb, 'docs', '{}'::jsonb, 'variante', '', 'obs', '', 'annot', ''));
  if pu is not null then d := jsonb_set(d, '{pu}', pu); end if;
  if docs is not null then d := jsonb_set(d, '{docs}', coalesce(d->'docs', '{}'::jsonb) || docs); end if;
  if variante is not null then d := jsonb_set(d, '{variante}', to_jsonb(variante)); end if;
  if deposer then
    re := d->>'statut' = 'deposee';
    d := d || jsonb_build_object('statut', 'deposee', 'date', public.now_ms());
    d := jsonb_set(d, '{docs,bpu}', 'true'::jsonb);
  end if;
  insert into public.records(coll, id, project_id, data) values ('offres', oid, c.project_id, d)
    on conflict (coll, id) do update set data = excluded.data;
  if deposer then
    select data into e from public.records where coll = 'entreprises' and id = eid;
    select data->>'nom' into pnom from public.records where coll = 'projects' and id = c.project_id;
    select 'lot ' || (data->>'num') || ' — ' || (data->>'intitule') into lnom from public.records where coll = 'lots' and id = lot;
    perform public._journal(c.project_id, e->>'nom', case when re then 'Offre redéposée' else 'Offre déposée' end || ' — ' || coalesce(lnom,''));
    perform public._mail(e->>'email', e->>'nom', 'Accusé de réception de votre offre — ' || coalesce(pnom,''),
      'Bonjour,' || E'\n\n' || 'Nous accusons réception de votre offre pour le ' || coalesce(lnom,'') || ' de l''opération « ' || coalesce(pnom,'')
      || ' », déposée le ' || public.fr_date(public.now_ms()) || '.' || E'\n\n'
      || 'Vous pouvez la modifier et la redéposer jusqu''au ' || public.fr_date(dl) || '.' || E'\n\n' || 'Cordialement,' || E'\n' || 'La maîtrise d''œuvre',
      c.project_id, 'accuse');
    perform public._mail_moe('Offre ' || case when re then 'redéposée' else 'reçue' end || ' — ' || coalesce(e->>'nom',''),
      coalesce(e->>'nom','') || ' a ' || case when re then 'redéposé' else 'déposé' end || ' son offre pour le ' || coalesce(lnom,'')
      || ' de l''opération « ' || coalesce(pnom,'') || ' ».', c.project_id, 'offre');
  end if;
  return d;
end $$;

create or replace function public.ent_lever(pid text, rid text) returns void language plpgsql security definer set search_path = public
as $$
declare eid text := public.my_ent(); r public.records; idx int; res jsonb; en text; pnom text;
begin
  if eid is null then raise exception 'Accès refusé'; end if;
  select * into r from public.records where coll = 'recep' and id = pid for update;
  select (ord - 1)::int, v into idx, res from jsonb_array_elements(coalesce(r.data->'reserves','[]'::jsonb)) with ordinality x(v, ord)
   where v->>'id' = rid and v->>'entrepriseId' = eid;
  if idx is null then raise exception 'Réserve introuvable'; end if;
  if res->>'statut' not in ('Ouverte', 'Contestée') then raise exception 'Cette réserve ne peut pas être déclarée levée'; end if;
  update public.records set data = jsonb_set(data, array['reserves', idx::text, 'statut'], '"Levée déclarée"'::jsonb) where coll = 'recep' and id = pid;
  select data->>'nom' into en from public.records where coll = 'entreprises' and id = eid;
  select data->>'nom' into pnom from public.records where coll = 'projects' and id = pid;
  perform public._journal(pid, en, 'Levée de la réserve n°' || (res->>'num') || ' déclarée par ' || coalesce(en,''));
  perform public._mail_moe('Réserve n°' || (res->>'num') || ' déclarée levée — ' || coalesce(pnom,''),
    coalesce(en,'') || ' déclare avoir levé la réserve n°' || (res->>'num') || ' (' || coalesce(res->>'loc','') || ' : ' || coalesce(res->>'desc','') || ').'
    || E'\n' || 'Merci de la vérifier et de confirmer la levée dans MONAS.', pid, 'reserve');
end $$;

create or replace function public.ent_doe(lot text, cle text, fichier jsonb) returns void language plpgsql security definer set search_path = public
as $$
declare eid text := public.my_ent(); a public.records; d jsonb;
begin
  if eid is null then raise exception 'Accès refusé'; end if;
  if cle not in ('doe','recol','ft','notice','essais','garanties') then raise exception 'Pièce inconnue'; end if;
  select * into a from public.records where coll = 'attrib' and id = lot and data->>'retenue' = eid;
  if a.id is null then raise exception 'Accès refusé'; end if;
  select data into d from public.records where coll = 'recep' and id = a.project_id for update;
  if d is null then raise exception 'La réception n''est pas encore ouverte'; end if;
  d := jsonb_set(d, '{doe}', coalesce(d->'doe', '{}'::jsonb));
  d := jsonb_set(d, array['doe', lot], coalesce(d#>array['doe', lot], '{}'::jsonb));
  d := jsonb_set(d, array['doe', lot, cle], fichier);
  update public.records set data = d where coll = 'recep' and id = a.project_id;
  perform public._journal(a.project_id, (select data->>'nom' from public.records where coll = 'entreprises' and id = eid),
    'DOE déposé — lot ' || (select data->>'num' from public.records where coll = 'lots' and id = lot) || ' : ' || coalesce(fichier->>'name', cle));
end $$;

create or replace function public.ent_action(aid text, statut text) returns void language plpgsql security definer set search_path = public
as $$
declare eid text := public.my_ent(); a public.records;
begin
  if eid is null then raise exception 'Accès refusé'; end if;
  if statut not in ('À réaliser', 'En cours', 'Réalisé') then raise exception 'Statut non autorisé'; end if;
  select * into a from public.records where coll = 'actions' and id = aid and data->>'resp' = eid;
  if a.id is null then raise exception 'Action introuvable'; end if;
  update public.records set data = jsonb_set(data, '{statut}', to_jsonb(statut)) where coll = 'actions' and id = aid;
  perform public._journal(a.project_id, (select data->>'nom' from public.records where coll = 'entreprises' and id = eid),
    'Action « ' || (a.data->>'libelle') || ' » → ' || statut);
end $$;

create or replace function public.ent_situation(lot text, mois text, montant numeric, obs text, fichier jsonb) returns void
language plpgsql security definer set search_path = public
as $$
declare eid text := public.my_ent(); a public.records; n int; sid text := 's' || replace(gen_random_uuid()::text, '-', ''); en text; lnum text;
begin
  if eid is null then raise exception 'Accès refusé'; end if;
  if montant is null or montant <= 0 then raise exception 'Montant positif attendu'; end if;
  select * into a from public.records where coll = 'attrib' and id = lot and data->>'retenue' = eid;
  if a.id is null then raise exception 'Accès refusé'; end if;
  select coalesce(max((data->>'num')::int), 0) + 1 into n from public.records where coll = 'situations' and data->>'lotId' = lot;
  select data->>'nom' into en from public.records where coll = 'entreprises' and id = eid;
  select data->>'num' into lnum from public.records where coll = 'lots' and id = lot;
  insert into public.records(coll, id, project_id, data) values ('situations', sid, a.project_id, jsonb_build_object(
    'id', sid, 'projectId', a.project_id, 'lotId', lot, 'entrepriseId', eid, 'num', n, 'mois', mois, 'montant', montant,
    'statut', 'Déposée', 'date', public.now_ms(), 'obs', coalesce(obs,''), 'fichier', fichier));
  if fichier is not null then
    insert into public.records(coll, id, project_id, data) values ('docs', 'd' || sid, a.project_id, jsonb_build_object(
      'id', 'd' || sid, 'projectId', a.project_id, 'nom', 'Situation n°' || n || ' — ' || coalesce(en,''), 'cat', 'Situations de paiement',
      'lotId', lot, 'date', public.now_ms(), 'version', 1, 'fichier', fichier));
  end if;
  perform public._journal(a.project_id, en, 'Situation n°' || n || ' déposée par ' || coalesce(en,'') || ' — lot ' || coalesce(lnum,'') || ' (' || montant || ' € HT)');
  perform public._mail_moe('Situation n°' || n || ' déposée — ' || coalesce(en,''),
    coalesce(en,'') || ' a déposé la situation n°' || n || ' (' || coalesce(mois,'') || ', ' || montant || ' € HT) pour le lot ' || coalesce(lnum,'') || '.'
    || E'\n' || 'Elle est à valider dans MONAS.', a.project_id, 'situation');
end $$;

-- ---------- sécurité : droits d'accès ----------
alter table public.records enable row level security;
alter table public.profiles enable row level security;
alter table public.membres enable row level security;
alter table public.config enable row level security;
alter table public.outbox enable row level security;

drop policy if exists records_moe on public.records;
create policy records_moe on public.records for all to authenticated using (public.is_moe()) with check (public.is_moe());
drop policy if exists records_moa_read on public.records;
create policy records_moa_read on public.records for select to authenticated using (
  public.my_role() = 'moa' and (coll = 'entreprises' or (coll <> 'articles' and project_id in (select public.moa_projects()))));
drop policy if exists records_moa_ins on public.records;
create policy records_moa_ins on public.records for insert to authenticated with check (
  public.my_role() = 'moa' and coll in ('pubSteps','docs','journal') and project_id in (select public.moa_projects()));
drop policy if exists records_moa_upd on public.records;
create policy records_moa_upd on public.records for update to authenticated
  using (public.my_role() = 'moa' and coll in ('pubSteps','docs') and project_id in (select public.moa_projects()))
  with check (public.my_role() = 'moa' and coll in ('pubSteps','docs') and project_id in (select public.moa_projects()));

drop policy if exists profiles_read on public.profiles;
create policy profiles_read on public.profiles for select to authenticated using (id = auth.uid() or public.is_moe());
drop policy if exists membres_moe on public.membres;
create policy membres_moe on public.membres for all to authenticated using (public.is_moe()) with check (public.is_moe());
drop policy if exists config_moe on public.config;
create policy config_moe on public.config for all to authenticated using (public.is_moe()) with check (public.is_moe());
drop policy if exists outbox_moe on public.outbox;
create policy outbox_moe on public.outbox for select to authenticated using (public.is_moe());

-- fonctions internes : non appelables depuis l'application
revoke execute on function public.envoyer_email(bigint) from public, anon, authenticated;
revoke execute on function public.emails_suivi() from public, anon, authenticated;
revoke execute on function public._mail(text,text,text,text,text,text) from public, anon, authenticated;
revoke execute on function public._mail_moe(text,text,text,text) from public, anon, authenticated;
revoke execute on function public._journal(text,text,text) from public, anon, authenticated;
revoke execute on function public.monas_relances() from public, anon, authenticated;
-- fonctions publiques : réservées aux utilisateurs connectés
revoke execute on function public.my_profile() from public, anon;
revoke execute on function public.portal_state() from public, anon;
revoke execute on function public.envoyer_mail(text,text,text,text,text,text) from public, anon;
revoke execute on function public.ent_offre(text,text,jsonb,jsonb,text,boolean) from public, anon;
revoke execute on function public.ent_lever(text,text) from public, anon;
revoke execute on function public.ent_doe(text,text,jsonb) from public, anon;
revoke execute on function public.ent_action(text,text) from public, anon;
revoke execute on function public.ent_situation(text,text,numeric,text,jsonb) from public, anon;
grant execute on function public.my_profile(), public.portal_state(), public.envoyer_mail(text,text,text,text,text,text),
  public.ent_offre(text,text,jsonb,jsonb,text,boolean), public.ent_lever(text,text), public.ent_doe(text,text,jsonb),
  public.ent_action(text,text), public.ent_situation(text,text,numeric,text,jsonb) to authenticated;

-- ---------- fichiers ----------
insert into storage.buckets(id, name, public) values ('fichiers', 'fichiers', false) on conflict (id) do nothing;

drop policy if exists monas_moe on storage.objects;
create policy monas_moe on storage.objects for all to authenticated
  using (bucket_id = 'fichiers' and public.is_moe()) with check (bucket_id = 'fichiers' and public.is_moe());
drop policy if exists monas_ent_depot on storage.objects;
create policy monas_ent_depot on storage.objects for insert to authenticated with check (
  bucket_id = 'fichiers' and (storage.foldername(name))[1] = 'ent' and (storage.foldername(name))[2] = public.my_ent());
drop policy if exists monas_moa_depot on storage.objects;
create policy monas_moa_depot on storage.objects for insert to authenticated with check (
  bucket_id = 'fichiers' and public.my_role() = 'moa' and (storage.foldername(name))[1] = 'p'
  and (storage.foldername(name))[2] in (select public.moa_projects()) and (storage.foldername(name))[3] = 'marche-public');
drop policy if exists monas_lecture on storage.objects;
create policy monas_lecture on storage.objects for select to authenticated using (
  bucket_id = 'fichiers' and (
       ((storage.foldername(name))[1] = 'ent' and (storage.foldername(name))[2] = public.my_ent())
    or ((storage.foldername(name))[1] = 'p' and (storage.foldername(name))[3] = 'dce' and (storage.foldername(name))[2] in (select public.ent_projects()))
    or ((storage.foldername(name))[1] = 'p' and (storage.foldername(name))[2] in (select public.moa_projects()))));

-- ---------- temps réel (mise à jour automatique des écrans) ----------
do $$ begin alter publication supabase_realtime add table public.records; exception when others then raise notice 'realtime : %', sqlerrm; end $$;

-- ---------- tâches planifiées ----------
do $$ begin
  perform cron.unschedule(jobid) from cron.job where jobname in ('monas_relances', 'monas_emails');
  perform cron.schedule('monas_relances', '7 * * * *', 'select public.monas_relances()');
  perform cron.schedule('monas_emails', '* * * * *', 'select public.emails_suivi()');
exception when others then raise notice 'cron : %', sqlerrm; end $$;

select 'MONAS : installation terminée' as resultat;
