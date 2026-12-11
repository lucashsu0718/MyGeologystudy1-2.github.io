-- =====================================================================
-- Global Intelligence Center — Supabase schema
-- 全球情報中心 — 資料庫結構
--
-- How to run / 執行方式:
--   Supabase Dashboard → SQL Editor → New query → paste all → Run
--
-- Safe to run more than once: it only creates what is missing and never
-- deletes data. 可重複執行：只建立缺少的部分，不會刪除任何資料。
--
-- Access model / 權限設計:
--   The daily agent uses the PUBLISHABLE (anon) key. It may read, insert
--   and update these 9 tables, but it can never delete rows or change the
--   schema. The Security Advisor may warn that anon policies are permissive;
--   that is intended — the key is kept as a network secret, not published.
--   排程使用 publishable（anon）金鑰：可讀、新增、更新，不能刪除、不能改結構。
-- =====================================================================

grant usage on schema public to anon;

-- 1. events — one row per news item or leader action (deduplicated by url)
create table if not exists public.events (
  id                 bigint generated always as identity primary key,
  title              text        not null,
  title_zh           text,
  source_name        text,
  url                text        not null unique,
  event_date         date        not null,
  category           text,       -- ai | semiconductors | geopolitics | economy | leaders | taiwan
  impact_score       smallint    check (impact_score between 1 and 10),
  summary_en         text,
  summary_zh         text,
  why_it_matters_en  text,
  why_it_matters_zh  text,
  future_watch_en    text,
  future_watch_zh    text,
  created_at         timestamptz not null default now()
);
create index if not exists events_event_date_idx on public.events (event_date desc);
create index if not exists events_category_idx   on public.events (category);

-- Taiwan lens and source checking (added 2026-12)
-- 台灣視角與查證紀錄（2026-12 新增）
--   taiwan_relevance  how much the event matters to Taiwan, 0-10 / 與台灣的關聯程度
--   verification      official | verified | single-source / 查證狀態
--   sources           confirming sources: [{"name": ..., "url": ...}] / 佐證來源
alter table public.events
  add column if not exists taiwan_relevance  smallint check (taiwan_relevance between 0 and 10),
  add column if not exists taiwan_impact_en  text,
  add column if not exists taiwan_impact_zh  text,
  add column if not exists verification      text,
  add column if not exists sources           jsonb not null default '[]'::jsonb;

-- 2-4. entities mentioned in each event (canonical English names)
create table if not exists public.people (
  id          bigint generated always as identity primary key,
  event_id    bigint      not null references public.events (id) on delete cascade,
  name        text        not null,   -- e.g. 'Donald Trump'
  role        text,
  created_at  timestamptz not null default now(),
  unique (event_id, name)
);
create index if not exists people_name_idx on public.people (name);

create table if not exists public.companies (
  id          bigint generated always as identity primary key,
  event_id    bigint      not null references public.events (id) on delete cascade,
  name        text        not null,   -- e.g. 'TSMC', 'NVIDIA'
  created_at  timestamptz not null default now(),
  unique (event_id, name)
);
create index if not exists companies_name_idx on public.companies (name);

create table if not exists public.countries (
  id          bigint generated always as identity primary key,
  event_id    bigint      not null references public.events (id) on delete cascade,
  name        text        not null,   -- e.g. 'United States', 'Taiwan'
  created_at  timestamptz not null default now(),
  unique (event_id, name)
);
create index if not exists countries_name_idx on public.countries (name);

-- 5. leader_activities — statements, policies, social posts, actions
create table if not exists public.leader_activities (
  id             bigint generated always as identity primary key,
  event_id       bigint      references public.events (id) on delete set null,
  leader_name    text        not null,
  activity_type  text,       -- statement | policy | social-post | action
  content_en     text        not null,
  content_zh     text,
  source_url     text        not null,
  activity_date  date        not null,
  impact_score   smallint    check (impact_score between 1 and 10),
  created_at     timestamptz not null default now(),
  unique (source_url, leader_name)
);
create index if not exists leader_activities_leader_idx on public.leader_activities (leader_name, activity_date desc);
create index if not exists leader_activities_event_idx  on public.leader_activities (event_id);

-- 6. event_correlations — links between a new event and a past one
create table if not exists public.event_correlations (
  id                   bigint generated always as identity primary key,
  current_event_id     bigint      not null references public.events (id) on delete cascade,
  past_event_id        bigint      not null references public.events (id) on delete cascade,
  correlation_type     text        not null,  -- escalation | continuation | reversal | response | pattern
  correlation_note_en  text,
  correlation_note_zh  text,
  created_at           timestamptz not null default now(),
  unique (current_event_id, past_event_id),
  check (current_event_id <> past_event_id)
);
create index if not exists event_correlations_past_idx on public.event_correlations (past_event_id);

-- 7. domain_status — one row per domain per day
create table if not exists public.domain_status (
  id                bigint generated always as identity primary key,
  domain            text        not null,   -- ai | semiconductors | geopolitics | economy | taiwan
  status_date       date        not null,
  risk_level        smallint    check (risk_level between 1 and 10),
  current_state_en  text,
  current_state_zh  text,
  key_developments  jsonb       not null default '[]'::jsonb,
  created_at        timestamptz not null default now(),
  unique (domain, status_date)
);

-- 8. trends — recurring themes; frequency = number of distinct days seen
create table if not exists public.trends (
  id              bigint generated always as identity primary key,
  trend_key       text        not null unique,   -- lowercase-hyphen slug, e.g. 'us-china-chip-export-controls'
  name_en         text        not null,
  name_zh         text,
  domain          text,
  description_en  text,
  description_zh  text,
  frequency       integer     not null default 1,
  first_seen      date        not null default current_date,
  last_seen       date        not null default current_date,
  updated_at      timestamptz not null default now()
);

-- 9. briefings — the full daily briefing and whether the email went out.
--    Keeps every briefing even if Gmail fails, so a silent delivery failure is visible next day.
create table if not exists public.briefings (
  id               bigint generated always as identity primary key,
  briefing_date    date        not null unique,
  subject          text        not null,
  body             text        not null,
  email_status     text,       -- drafted | sent | failed: <reason>
  pipeline_status  text,
  created_at       timestamptz not null default now()
);

-- record_trend: insert a trend, or bump its frequency at most once per day
create or replace function public.record_trend(
  p_trend_key       text,
  p_name_en         text,
  p_name_zh         text default null,
  p_domain          text default null,
  p_description_en  text default null,
  p_description_zh  text default null,
  p_seen            date default current_date
) returns public.trends
language sql
security invoker
set search_path = ''
as $$
  insert into public.trends as t
    (trend_key, name_en, name_zh, domain, description_en, description_zh, frequency, first_seen, last_seen)
  values
    (lower(p_trend_key), p_name_en, p_name_zh, p_domain, p_description_en, p_description_zh, 1, p_seen, p_seen)
  on conflict (trend_key) do update set
    name_en        = excluded.name_en,
    name_zh        = coalesce(excluded.name_zh, t.name_zh),
    domain         = coalesce(excluded.domain, t.domain),
    description_en = coalesce(excluded.description_en, t.description_en),
    description_zh = coalesce(excluded.description_zh, t.description_zh),
    frequency      = t.frequency + case when excluded.last_seen > t.last_seen then 1 else 0 end,
    last_seen      = greatest(t.last_seen, excluded.last_seen),
    updated_at     = now()
  returning *;
$$;
grant execute on function public.record_trend(text, text, text, text, text, text, date) to anon;

-- Row Level Security: anon may select / insert / update; no delete policy and no delete grant.
do $$
declare
  t text;
begin
  foreach t in array array['events', 'people', 'companies', 'countries',
                           'leader_activities', 'event_correlations', 'domain_status', 'trends',
                           'briefings'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on table public.%I from anon, authenticated', t);
    execute format('grant select, insert, update on table public.%I to anon', t);
    if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = t and policyname = 'agent_select') then
      execute format('create policy agent_select on public.%I for select to anon using (true)', t);
    end if;
    if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = t and policyname = 'agent_insert') then
      execute format('create policy agent_insert on public.%I for insert to anon with check (true)', t);
    end if;
    if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = t and policyname = 'agent_update') then
      execute format('create policy agent_update on public.%I for update to anon using (true) with check (true)', t);
    end if;
  end loop;
end
$$;

-- Ask the Data API to reload its schema cache so the new tables are visible immediately.
notify pgrst, 'reload schema';
