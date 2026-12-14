-- =====================================================================
-- MSM collection database: import functions (part 1)
-- Requires schema.sql.  Lives in its own schema so the public API role
-- never gets access to it.
--
-- Rules shared by every upsert_* function
--   * Input is one XML fragment; the return value is the primary key (lref).
--   * Only <value lang="neutral"> is used for coded/multilingual fields.
--   * A blank or missing value never erases data that is already stored,
--     unless the function says it is authoritative for that record.
--   * Anything with no lref is skipped (returns null).
--   * Values are cast defensively: junk in a numeric field becomes null
--     instead of aborting a 10K-record load.
-- =====================================================================
 
create schema if not exists import;
 
-- ---- small helpers --------------------------------------------------
 
-- Trim; empty string becomes null.
create or replace function import.blank(t text) returns text
language sql immutable as $$ select nullif(btrim(t), '') $$;
 
-- Integer or null (accepts negative years, rejects anything else).
create or replace function import.to_int(t text) returns integer
language sql immutable as $$
  select case when btrim(t) ~ '^-?[0-9]{1,9}$' then btrim(t)::integer end
$$;
 
-- ---- creator --------------------------------------------------------
 
-- p_xml is one <Production> group from an object record:
--   <Production> <creator.lref/> <creator/> <creator.date_start/>
--                <creator.date_end/> <creator.history/> ... </Production>
-- (A compact creator export will need a second parser; the upsert below
--  does not care where the values came from.)
--
-- p_authoritative = false (default, used when reading object records):
--     non-blank values overwrite, blanks never erase.
-- p_authoritative = true  (use for a clean creator export):
--     the row is replaced exactly, so a blank history clears the history.
--     The name is the one exception: it can never become null.
create or replace function import.upsert_creator(
  p_xml xml, p_authoritative boolean default false)
returns integer
language plpgsql as $$
declare
  r record;
begin
  select import.to_int(x.id)         as id,
         import.blank(x.nm)          as nm,
         import.to_int(x.birth)      as birth,
         import.to_int(x.death)      as death,
         import.blank(x.history)     as history
    into r
    from xmltable('/Production' passing p_xml columns
           id      text path 'creator.lref',
           nm      text path 'creator',
           birth   text path 'creator.date_start',
           death   text path 'creator.date_end',
           history text path 'creator.history') x;
 
  if r.id is null then
    return null;                              -- no lref: skip
  end if;
  if r.nm is null
     and not exists (select 1 from museum.creator where creator_id = r.id) then
    raise exception 'upsert_creator: creator % has no name', r.id;
  end if;
 
  insert into museum.creator as c (creator_id, name, birth_year, death_year, history)
  values (r.id,
          coalesce(r.nm, (select name from museum.creator where creator_id = r.id)),
          r.birth, r.death, r.history)
  on conflict (creator_id) do update set
    name       = coalesce(excluded.name, c.name),
    birth_year = case when p_authoritative then excluded.birth_year
                      else coalesce(excluded.birth_year, c.birth_year) end,
    death_year = case when p_authoritative then excluded.death_year
                      else coalesce(excluded.death_year, c.death_year) end,
    history    = case when p_authoritative then excluded.history
                      else coalesce(excluded.history, c.history) end;
  return r.id;
end $$;
 
-- ---- creator role ---------------------------------------------------
 
-- Production/creator.role.lref + creator.role
create or replace function import.upsert_creator_role(p_id integer, p_role text)
returns integer
language plpgsql as $$
begin
  if p_id is null then return null; end if;
  insert into museum.creator_role as r (creator_role_id, creator_role)
  values (p_id, coalesce(import.blank(p_role), 'role ' || p_id))
  on conflict (creator_role_id) do update
    set creator_role = coalesce(import.blank(p_role), r.creator_role);
  return p_id;
end $$;
 
-- ---- term -----------------------------------------------------------
 
-- Id + label form, used while reading object records
-- (material.lref/material, technique.lref/technique, ...).
-- Never touches the term's types, so a thesaurus load is not undone.
create or replace function import.upsert_term(p_term_id integer, p_term text)
returns integer
language plpgsql as $$
begin
  if p_term_id is null then return null; end if;
  insert into museum.term as t (term_id, term)
  values (p_term_id, coalesce(import.blank(p_term), 'term ' || p_term_id))
  on conflict (term_id) do update
    set term = coalesce(import.blank(p_term), t.term);
  return p_term_id;
end $$;
 
-- Full thesaurus record form (terms.xml): one <record>.
-- Authoritative for the term's types: they are replaced by the set in
-- the record (an unknown type code is added to term_type on the fly).
create or replace function import.upsert_term(p_xml xml)
returns integer
language plpgsql as $$
declare
  r record;
  c record;
  v_id integer;
begin
  select import.to_int(x.id) as id, import.to_int(x.attr_id) as attr_id,
         import.blank(x.term) as term
    into r
    from xmltable('/record' passing p_xml columns
           id      text path 'priref',
           attr_id text path '@priref',
           term    text path 'term') x;
 
  v_id := import.upsert_term(coalesce(r.id, r.attr_id), r.term);
  if v_id is null then return null; end if;
 
  delete from museum.term_term_type where term_id = v_id;
  for c in
    select import.blank(t.code) as code, import.blank(t.label) as label
      from xmltable('/record/term.type' passing p_xml columns
             code  text path 'value[@lang="neutral"]',
             label text path 'value[@lang="0"]') t
  loop
    continue when c.code is null;
    insert into museum.term_type as tt (term_type, label)
    values (c.code, c.label)
    on conflict (term_type) do update set label = coalesce(tt.label, excluded.label);
 
    insert into museum.term_term_type (term_id, term_type_id)
    select v_id, term_type_id from museum.term_type where term_type = c.code
    on conflict (term_id, term_type_id) do nothing;
  end loop;
  return v_id;
end $$;
 
-- =====================================================================
-- Part 2: more helpers and the remaining entities
-- =====================================================================
 
-- Safe casts: junk becomes null instead of aborting the load.
create or replace function import.to_date(t text) returns date
language plpgsql immutable as $$
begin
  if btrim(t) ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then return btrim(t)::date; end if;
  return null;
exception when others then
  return null;
end $$;
 
create or replace function import.to_ts(t text) returns timestamptz
language plpgsql stable as $$
begin
  if btrim(t) ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9]{2}:[0-9]{2}(:[0-9]{2})?$' then
    return btrim(t)::timestamptz;
  end if;
  return null;
exception when others then
  return null;
end $$;
 
create or replace function import.to_uuid(t text) returns uuid
language sql immutable as $$
  select case when btrim(t) ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
              then btrim(t)::uuid end
$$;
 
-- ---- collection -----------------------------------------------------
-- p_xml: one <Collection> group (collection.name.lref, collection.name).
create or replace function import.upsert_collection(p_xml xml) returns integer
language plpgsql as $$
declare r record;
begin
  if p_xml is null then return null; end if;
  select import.to_int(x.id) as id, import.blank(x.nm) as nm
    into r
    from xmltable('/Collection' passing p_xml columns
           id text path 'collection.name.lref',
           nm text path 'collection.name') x;
  if r.id is null then return null; end if;
  if r.nm is null and not exists (select 1 from museum.collection where collection_id = r.id) then
    raise exception 'upsert_collection: collection % has no name', r.id;
  end if;
  insert into museum.collection as c (collection_id, name)
  values (r.id, coalesce(r.nm, (select name from museum.collection where collection_id = r.id)))
  on conflict (collection_id) do update set name = coalesce(r.nm, c.name);
  return r.id;
end $$;
 
-- ---- exhibition -----------------------------------------------------
-- p_xml: one <Exhibitions> group.  Blank values never erase.
create or replace function import.upsert_exhibition(p_xml xml) returns integer
language plpgsql as $$
declare r record;
begin
  if p_xml is null then return null; end if;
  select import.to_int(x.id) as id, import.blank(x.nm) as nm, import.blank(x.ref) as ref,
         import.to_date(x.ds) as ds, import.to_date(x.de) as de
    into r
    from xmltable('/Exhibitions' passing p_xml columns
           id  text path 'exhibition.lref',
           nm  text path 'exhibition',
           ref text path 'exhibition.reference_number',
           ds  text path 'exhibition.date.start',
           de  text path 'exhibition.date.end') x;
  if r.id is null then return null; end if;
  if r.nm is null and not exists (select 1 from museum.exhibition where exhibition_id = r.id) then
    raise exception 'upsert_exhibition: exhibition % has no name', r.id;
  end if;
  insert into museum.exhibition as e (exhibition_id, name, reference_number, date_start, date_end)
  values (r.id, coalesce(r.nm, (select name from museum.exhibition where exhibition_id = r.id)),
          r.ref, r.ds, r.de)
  on conflict (exhibition_id) do update set
    name             = coalesce(excluded.name, e.name),
    reference_number = coalesce(excluded.reference_number, e.reference_number),
    date_start       = coalesce(excluded.date_start, e.date_start),
    date_end         = coalesce(excluded.date_end, e.date_end);
  return r.id;
end $$;
 
-- ---- media ----------------------------------------------------------
-- Returns null (row skipped) when there is no id, or no file name for a new media row.
create or replace function import.upsert_media(p_id integer, p_file text) returns integer
language plpgsql as $$
begin
  if p_id is null then return null; end if;
  if import.blank(p_file) is null
     and not exists (select 1 from museum.media where media_id = p_id) then
    return null;
  end if;
  insert into museum.media as m (media_id, file_name)
  values (p_id, coalesce(import.blank(p_file), (select file_name from museum.media where media_id = p_id)))
  on conflict (media_id) do update set file_name = coalesce(import.blank(p_file), m.file_name);
  return p_id;
end $$;
 
-- ---- small type lookups (id + label; label never erased) ------------
create or replace function import.upsert_description_type(p_id integer, p_label text) returns integer
language plpgsql as $$
begin
  if p_id is null then return null; end if;
  insert into museum.description_type as t (description_type_id, description_type)
  values (p_id, coalesce(import.blank(p_label), 'type ' || p_id))
  on conflict (description_type_id) do update
    set description_type = coalesce(import.blank(p_label), t.description_type);
  return p_id;
end $$;
 
create or replace function import.upsert_alternative_number_type(p_id integer, p_label text) returns integer
language plpgsql as $$
begin
  if p_id is null then return null; end if;
  insert into museum.alternative_number_type as t (alternative_number_type_id, alternative_number_type)
  values (p_id, coalesce(import.blank(p_label), 'type ' || p_id))
  on conflict (alternative_number_type_id) do update
    set alternative_number_type = coalesce(import.blank(p_label), t.alternative_number_type);
  return p_id;
end $$;
 
-- A type seen for the first time is created NOT public; an existing
-- type keeps its is_public setting.  Flip it in the table to publish.
create or replace function import.upsert_free_text_type(p_id integer, p_label text) returns integer
language plpgsql as $$
begin
  if p_id is null then return null; end if;
  insert into museum.free_text_type as t (free_text_type_id, free_text_type)
  values (p_id, coalesce(import.blank(p_label), 'type ' || p_id))
  on conflict (free_text_type_id) do update
    set free_text_type = coalesce(import.blank(p_label), t.free_text_type);
  return p_id;
end $$;
