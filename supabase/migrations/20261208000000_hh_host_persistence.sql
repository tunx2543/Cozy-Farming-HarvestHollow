-- Durable storage primitives for the hosted multi-farm server.
-- Additive only: this does not alter or copy any existing Cozy Farming tables/data.
create table if not exists public.hh_host_farms (
  id text primary key check (id ~ '^[a-z2-7]{12}$'),
  created_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  meta jsonb not null default '{}'::jsonb,
  snapshot jsonb,
  server_state jsonb not null default '{}'::jsonb,
  snapshot_version bigint not null default 0 check (snapshot_version >= 0),
  last_version bigint not null default 0 check (last_version >= snapshot_version),
  last_backup_at timestamptz
);

create table if not exists public.hh_host_events (
  farm_id text not null references public.hh_host_farms(id) on delete cascade,
  version bigint not null check (version > 0),
  event jsonb not null,
  created_at timestamptz not null default now(),
  primary key (farm_id, version)
);

create index if not exists hh_host_events_created_idx
  on public.hh_host_events (created_at);

create table if not exists public.hh_host_backups (
  farm_id text not null references public.hh_host_farms(id) on delete cascade,
  version bigint not null check (version >= 0),
  snapshot jsonb not null,
  server_state jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  primary key (farm_id, version)
);

alter table public.hh_host_farms enable row level security;
alter table public.hh_host_events enable row level security;
alter table public.hh_host_backups enable row level security;

revoke all on public.hh_host_farms, public.hh_host_events, public.hh_host_backups from anon, authenticated;
grant all on public.hh_host_farms, public.hh_host_events, public.hh_host_backups to service_role;

create or replace function public.hh_append_farm_event(p_farm_id text, p_version bigint, p_event jsonb)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  current_version bigint;
begin
  select last_version into current_version
  from public.hh_host_farms
  where id = p_farm_id
  for update;

  if not found then
    raise exception 'farm not found';
  end if;
  if p_version <> current_version + 1 then
    raise exception 'farm event version conflict: expected %, received %', current_version + 1, p_version;
  end if;

  insert into public.hh_host_events (farm_id, version, event)
  values (p_farm_id, p_version, p_event);

  update public.hh_host_farms
  set last_version = p_version, updated_at = now()
  where id = p_farm_id;

  return true;
end;
$$;

create or replace function public.hh_save_farm_snapshot(
  p_farm_id text,
  p_version bigint,
  p_snapshot jsonb,
  p_server_state jsonb default '{}'::jsonb
)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  current_snapshot_version bigint;
  current_last_version bigint;
  backup_at timestamptz;
  saved_at timestamptz := now();
begin
  select snapshot_version, last_version, last_backup_at
    into current_snapshot_version, current_last_version, backup_at
  from public.hh_host_farms
  where id = p_farm_id
  for update;

  if not found then
    raise exception 'farm not found';
  end if;
  if p_version < current_snapshot_version or p_version > current_last_version then
    raise exception 'snapshot version is outside the committed event range';
  end if;

  update public.hh_host_farms
  set snapshot = p_snapshot,
      server_state = coalesce(p_server_state, '{}'::jsonb),
      snapshot_version = p_version,
      updated_at = saved_at
  where id = p_farm_id;

  if backup_at is null or saved_at - backup_at >= interval '1 hour' then
    insert into public.hh_host_backups (farm_id, version, snapshot, server_state)
    values (p_farm_id, p_version, p_snapshot, coalesce(p_server_state, '{}'::jsonb))
    on conflict (farm_id, version) do nothing;
    update public.hh_host_farms set last_backup_at = saved_at where id = p_farm_id;
  end if;

  delete from public.hh_host_events where farm_id = p_farm_id and version <= p_version;
  return true;
end;
$$;

revoke all on function public.hh_append_farm_event(text, bigint, jsonb) from public, anon, authenticated;
revoke all on function public.hh_save_farm_snapshot(text, bigint, jsonb, jsonb) from public, anon, authenticated;
grant execute on function public.hh_append_farm_event(text, bigint, jsonb) to service_role;
grant execute on function public.hh_save_farm_snapshot(text, bigint, jsonb, jsonb) to service_role;
