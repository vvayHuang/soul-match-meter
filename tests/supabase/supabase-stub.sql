-- Just enough of Supabase for the migration to run on a plain PostgreSQL:
-- the two client roles, auth.users and auth.uid(). Tests act as a user with
--     set local role authenticated; set local request.jwt.claim.sub = '<uuid>';
do $$ begin
  -- Roles are shared by every database on a server, so they may be there already.
  if not exists (select from pg_roles where rolname = 'anon') then create role anon nologin; end if;
  if not exists (select from pg_roles where rolname = 'authenticated') then create role authenticated nologin; end if;
end $$;
create schema auth;
grant usage on schema auth to anon, authenticated;
grant usage on schema public to anon, authenticated;
create table auth.users (id uuid primary key);
create function auth.uid() returns uuid language sql stable as $$
  select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
$$;
-- Supabase gives the client roles everything on new tables by default; the
-- migration has to take that back itself.
alter default privileges in schema public grant all on tables to anon, authenticated;
alter default privileges in schema public grant all on functions to anon, authenticated;
