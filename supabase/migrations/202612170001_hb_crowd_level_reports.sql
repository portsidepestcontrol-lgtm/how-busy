-- How Busy? anonymous crowd-level reports
-- Isolated from hb_crowd_reports and Premium demographic trend functions.
-- Review-only migration: do not apply to production until explicitly approved.

create table if not exists public.hb_crowd_level_reports (
  id bigint generated always as identity primary key,
  device_id text not null,
  venue_id text not null,
  crowd_level text not null check (crowd_level in ('quiet','moderate','busy')),
  created_at timestamptz not null default now()
);

create index if not exists hb_crowd_level_reports_venue_recent_idx
  on public.hb_crowd_level_reports (venue_id, created_at desc);

create index if not exists hb_crowd_level_reports_device_venue_recent_idx
  on public.hb_crowd_level_reports (device_id, venue_id, created_at desc);

alter table public.hb_crowd_level_reports enable row level security;

revoke all on table public.hb_crowd_level_reports from anon, authenticated;
revoke all on sequence public.hb_crowd_level_reports_id_seq from anon, authenticated;

create or replace function public.submit_hb_crowd_level_report(
  p_device_id text,
  p_venue_id text,
  p_crowd_level text
)
returns void
language plpgsql
security definer
set search_path to ''
as $function$
begin
  if p_device_id is null or length(p_device_id) < 20 or length(p_device_id) > 100 then
    raise exception 'Invalid device id';
  end if;
  if p_venue_id is null or length(trim(p_venue_id)) = 0 or length(p_venue_id) > 120 then
    raise exception 'Invalid venue id';
  end if;
  if p_crowd_level is null or p_crowd_level not in ('quiet','moderate','busy') then
    raise exception 'Invalid crowd level';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(p_device_id || ':' || p_venue_id, 0)
  );

  if not exists (
    select 1
    from public.hb_venue_presence vp
    where vp.device_id = p_device_id
      and vp.venue_id = p_venue_id
      and vp.active = true
      and vp.expires_at > pg_catalog.now()
  ) then
    raise exception 'Crowd reports require an active presence at this venue';
  end if;

  if exists (
    select 1
    from public.hb_crowd_level_reports r
    where r.device_id = p_device_id
      and r.venue_id = p_venue_id
      and r.created_at > pg_catalog.now() - interval '30 minutes'
  ) then
    raise exception 'You have already reported this venue. Try again in 30 minutes';
  end if;

  insert into public.hb_crowd_level_reports(device_id, venue_id, crowd_level)
  values (p_device_id, p_venue_id, p_crowd_level);
end;
$function$;

create or replace function public.get_hb_crowd_level_summary(p_venue_id text)
returns jsonb
language sql
stable
security definer
set search_path to ''
as $function$
  with recent as (
    select crowd_level, count(*)::integer as votes
    from public.hb_crowd_level_reports
    where venue_id = p_venue_id
      and created_at > pg_catalog.now() - interval '30 minutes'
    group by crowd_level
  ),
  totals as (
    select
      coalesce(sum(votes), 0)::integer as total,
      coalesce(sum(votes) filter (where crowd_level = 'quiet'), 0)::integer as quiet,
      coalesce(sum(votes) filter (where crowd_level = 'moderate'), 0)::integer as moderate,
      coalesce(sum(votes) filter (where crowd_level = 'busy'), 0)::integer as busy
    from recent
  )
  select jsonb_build_object(
    'total', total,
    'quiet', quiet,
    'moderate', moderate,
    'busy', busy,
    'level', case
      when total = 0 then null
      when busy >= moderate and busy >= quiet then 'busy'
      when moderate >= quiet then 'moderate'
      else 'quiet'
    end
  )
  from totals;
$function$;

revoke all on function public.submit_hb_crowd_level_report(text,text,text) from public;
revoke all on function public.get_hb_crowd_level_summary(text) from public;
grant execute on function public.submit_hb_crowd_level_report(text,text,text) to anon, authenticated;
grant execute on function public.get_hb_crowd_level_summary(text) to anon, authenticated;
