-- =====================================================================
-- MSM collection database: import functions (part 3, objects)
-- Requires schema.sql and import.sql.
--
-- import.upsert_object(xml)  one <record>  ->  object_id (or null)
--
--   * Only publish_on_web = 'x' is stored.  A record without it is not
--     loaded, and if the object was loaded earlier it is deleted (child
--     rows cascade).  Returns null in that case.
--   * The record is authoritative for the object row and for every child
--     row without an lref: those are deleted and re-inserted.
--   * Entities with an lref (creator, term, collection, exhibition, media,
--     small type lookups) are upserted through their own functions and
--     never erased by a blank value.
--   * Free text is kept only for types with free_text_type.is_public, and
--     only when free_text.confidential is blank.
--   * The object's search row is rebuilt at the end (reindex_object).
--   * Everything runs in the caller's transaction: if any part fails, the
--     whole object is left as it was.
-- =====================================================================
 
-- ---- search index row ------------------------------------------------
-- Weights:  A title, creator names
--           B subject, object category, medium, material, technique, support
--           C description, label, inscription
--           D free text, alternative number
-- (Creator nationality is not in the data yet; add it to B or D when it is.)
create or replace function import.reindex_object(p_object_id integer) returns void
language plpgsql as $$
declare
  v_title   text;
  v_creator text;
  v_b       text;
  v_c       text;
  v_d       text;
begin
  select string_agg(title, ' ; ' order by sort_order)
    into v_title from museum.title where object_id = p_object_id;
 
  -- all roles are searchable (only makers are a facet)
  select string_agg(c.name, ' ; ' order by oc.sort_order, oc.object_creator_id)
    into v_creator
    from museum.object_creator oc join museum.creator c using (creator_id)
   where oc.object_id = p_object_id;
 
  select concat_ws(' ; ',
           (select medium from museum.object where object_id = p_object_id),
           (select string_agg(t.term, ' ; ') from museum.object_subject  x join museum.term t using (term_id) where x.object_id = p_object_id),
           (select string_agg(t.term, ' ; ') from museum.object_category x join museum.term t using (term_id) where x.object_id = p_object_id),
           (select string_agg(t.term, ' ; ') from museum.object_material x join museum.term t using (term_id) where x.object_id = p_object_id),
           (select string_agg(t.term, ' ; ') from museum.object_technique x join museum.term t using (term_id) where x.object_id = p_object_id),
           (select string_agg(t.term, ' ; ') from museum.object_support  x join museum.term t using (term_id) where x.object_id = p_object_id))
    into v_b;
 
  select concat_ws(' ',
           (select string_agg(description, ' ') from museum.description where object_id = p_object_id),
           (select string_agg(label, ' ')       from museum.label       where object_id = p_object_id),
           (select string_agg(inscription, ' ') from museum.inscription where object_id = p_object_id))
    into v_c;
 
  select concat_ws(' ',
           (select string_agg(free_text, ' ')         from museum.free_text         where object_id = p_object_id),
           (select string_agg(alternative_number, ' ') from museum.alternative_number where object_id = p_object_id))
    into v_d;
 
  insert into museum.object_search as s (object_id, tsv, title_text, creator_text)
  values (
    p_object_id,
      setweight(to_tsvector('english', public.unaccent(coalesce(v_title, '')   || ' ' || coalesce(v_creator, ''))), 'A')
   || setweight(to_tsvector('english', public.unaccent(coalesce(v_b, ''))), 'B')
   || setweight(to_tsvector('english', public.unaccent(coalesce(v_c, ''))), 'C')
   || setweight(to_tsvector('english', public.unaccent(coalesce(v_d, ''))), 'D'),
    public.unaccent(coalesce(v_title, '')),
    public.unaccent(coalesce(v_creator, '')))
  on conflict (object_id) do update
    set tsv = excluded.tsv, title_text = excluded.title_text, creator_text = excluded.creator_text;
end $$;
 
-- ---- the object ------------------------------------------------------
create or replace function import.upsert_object(p_xml xml) returns integer
language plpgsql as $$
declare
  r            record;
  g            record;
  v_id         integer;
  v_creator    integer;
  v_role       integer;
  v_exhibition integer;
begin
  select import.to_int(coalesce(x.id, x.attr_id)) as id,
         lower(import.blank(x.publish))            as publish,
         import.blank(x.object_number)             as object_number,
         import.to_uuid(x.guid)                    as guid,
         import.blank(x.record_type)               as record_type,
         import.blank(x.legal_status)              as legal_status,
         import.blank(x.activity_status)           as activity_status,
         import.to_int(x.date_start)               as date_start,
         import.to_int(x.date_end)                 as date_end,
         import.blank(x.date_text)                 as date_text,
         import.blank(x.medium)                    as medium,
         import.blank(x.dimensions)                as dimensions,
         import.blank(x.edition)                   as edition,
         coalesce(import.blank(x.credit_ext), import.blank(x.credit)) as credit_line,
         import.blank(x.provenance)                as provenance,
         import.to_ts(x.modified)                  as modified_at,
         x.collection                              as collection
    into r
    from xmltable('/record' passing p_xml columns
           id              text path 'priref',
           attr_id         text path '@priref',
           publish         text path 'publish_on_web[1]',
           object_number   text path 'object_number[1]',
           guid            text path 'guid[1]',
           record_type     text path 'record_type/value[@lang="neutral"]',
           legal_status    text path 'legal_status/value[@lang="neutral"]',
           activity_status text path 'activity_status/value[@lang="neutral"]',
           date_start      text path 'Dating[1]/dating.date.start',
           date_end        text path 'Dating[1]/dating.date.end',
           date_text       text path 'production_date_text[1]',
           medium          text path 'medium[1]',
           dimensions      text path 'dimension.free[1]',
           edition         text path 'edition[1]',
           credit_ext      text path 'credit_line.external[1]',
           credit          text path 'credit_line[1]',
           provenance      text path 'provenance_summary[1]',
           modified        text path '@modification',
           collection      xml  path 'Collection[1]') x;
 
  v_id := r.id;
  if v_id is null then
    raise exception 'upsert_object: record has no priref';
  end if;
 
  -- Unpublished: make sure it is not in the database.
  if r.publish is distinct from 'x' then
    delete from museum.object where object_id = v_id;
    return null;
  end if;
 
  if r.object_number is null then
    raise exception 'upsert_object: object % has no object_number', v_id;
  end if;
 
  insert into museum.object as o (
    object_id, object_number, guid, record_type, legal_status, activity_status,
    collection_id, date_start, date_end, date_text, medium, dimensions,
    edition, credit_line, provenance, modified_at)
  values (
    v_id, r.object_number, r.guid, r.record_type, r.legal_status, r.activity_status,
    import.upsert_collection(r.collection), r.date_start, r.date_end, r.date_text,
    r.medium, r.dimensions, r.edition, r.credit_line, r.provenance, r.modified_at)
  on conflict (object_id) do update set
    object_number   = excluded.object_number,
    guid            = excluded.guid,
    record_type     = excluded.record_type,
    legal_status    = excluded.legal_status,
    activity_status = excluded.activity_status,
    collection_id   = excluded.collection_id,
    date_start      = excluded.date_start,
    date_end        = excluded.date_end,
    date_text       = excluded.date_text,
    medium          = excluded.medium,
    dimensions      = excluded.dimensions,
    edition         = excluded.edition,
    credit_line     = excluded.credit_line,
    provenance      = excluded.provenance,
    modified_at     = excluded.modified_at;
 
  -- Drop every child row; they are rebuilt from this record below.
  delete from museum.title              where object_id = v_id;
  delete from museum.description        where object_id = v_id;
  delete from museum.label              where object_id = v_id;
  delete from museum.inscription        where object_id = v_id;
  delete from museum.alternative_number where object_id = v_id;
  delete from museum.free_text          where object_id = v_id;
  delete from museum.object_creator     where object_id = v_id;
  delete from museum.object_media       where object_id = v_id;
  delete from museum.object_exhibition  where object_id = v_id;
  delete from museum.object_material    where object_id = v_id;
  delete from museum.object_technique   where object_id = v_id;
  delete from museum.object_support     where object_id = v_id;
  delete from museum.object_category    where object_id = v_id;
  delete from museum.object_subject     where object_id = v_id;
  delete from museum.object_name        where object_id = v_id;
 
  -- Titles
  insert into museum.title (object_id, sort_order, title)
  select v_id, x.n, import.blank(x.title)
    from xmltable('/record/Titles' passing p_xml columns
           n for ordinality, title text path 'title[1]') x
   where import.blank(x.title) is not null;
 
  -- Descriptions (all types are kept)
  perform import.upsert_description_type(import.to_int(x.tid), x.tlabel)
     from xmltable('/record/Description' passing p_xml columns
            tid text path 'description.type.lref', tlabel text path 'description.type') x;
  insert into museum.description (object_id, description_type_id, sort_order, description)
  select v_id, import.to_int(x.tid), x.n, import.blank(x.body)
    from xmltable('/record/Description' passing p_xml columns
           n for ordinality, tid text path 'description.type.lref',
           body text path 'description[1]') x
   where import.blank(x.body) is not null;
 
  -- Labels
  insert into museum.label (object_id, sort_order, label)
  select v_id, x.n, import.blank(x.body)
    from xmltable('/record/Label' passing p_xml columns
           n for ordinality, body text path 'label.text[1]') x
   where import.blank(x.body) is not null;
 
  -- Inscriptions
  insert into museum.inscription (object_id, sort_order, inscription)
  select v_id, x.n, import.blank(x.body)
    from xmltable('/record/Inscription' passing p_xml columns
           n for ordinality, body text path 'inscription.content[1]') x
   where import.blank(x.body) is not null;
 
  -- Alternative numbers
  perform import.upsert_alternative_number_type(import.to_int(x.tid), x.tlabel)
     from xmltable('/record/Alternative_number' passing p_xml columns
            tid text path 'alternative_number.type.lref', tlabel text path 'alternative_number.type') x;
  insert into museum.alternative_number (object_id, alternative_number_type_id, sort_order, alternative_number)
  select v_id, import.to_int(x.tid), x.n, import.blank(x.num)
    from xmltable('/record/Alternative_number' passing p_xml columns
           n for ordinality, tid text path 'alternative_number.type.lref',
           num text path 'alternative_number[1]') x
   where import.blank(x.num) is not null;
 
  -- Free text: public types only, and never when flagged confidential.
  perform import.upsert_free_text_type(import.to_int(x.tid), x.tlabel)
     from xmltable('/record/Free_texts' passing p_xml columns
            tid text path 'free_text.type.lref', tlabel text path 'free_text.type') x;
  insert into museum.free_text (object_id, free_text_type_id, sort_order, free_text)
  select v_id, ft.free_text_type_id, x.n, import.blank(x.body)
    from xmltable('/record/Free_texts' passing p_xml columns
           n for ordinality, tid text path 'free_text.type.lref',
           body text path 'free_text.content[1]',
           confidential text path 'free_text.confidential[1]') x
    join museum.free_text_type ft on ft.free_text_type_id = import.to_int(x.tid)
   where ft.is_public
     and import.blank(x.confidential) is null
     and import.blank(x.body) is not null;
 
  -- Creators (one <Production> group each)
  for g in
    select p.n, p.grp, import.to_int(p.role_id) as role_id, p.role
      from xmltable('/record/Production' passing p_xml columns
             n for ordinality, grp xml path '.',
             role_id text path 'creator.role.lref', role text path 'creator.role') p
  loop
    v_creator := import.upsert_creator(g.grp);
    continue when v_creator is null;
    v_role := coalesce(import.upsert_creator_role(g.role_id, g.role), 0);   -- 0 = unspecified
    insert into museum.object_creator (object_id, creator_id, creator_role_id, sort_order)
    values (v_id, v_creator, v_role, g.n)
    on conflict do nothing;
  end loop;
 
  -- Media
  insert into museum.object_media (object_id, media_id, sort_order)
  select v_id, x.media_id, x.n
    from (select m.n,
                 import.upsert_media(import.to_int(m.id),
                                     coalesce(import.blank(m.ref), m.orig)) as media_id
            from xmltable('/record/Media' passing p_xml columns
                   n for ordinality, id text path 'media.reference.lref',
                   ref text path 'media.reference[1]',
                   orig text path 'media.original_file_name[1]') m) x
   where x.media_id is not null
  on conflict do nothing;
 
  -- Exhibitions (one <Exhibitions> group each; item_link is the link's own id)
  for g in
    select e.grp,
           coalesce(import.to_int(e.link_lref), import.to_int(e.link)) as link_id,
           import.blank(e.status) as status
      from xmltable('/record/Exhibitions' passing p_xml columns
             grp xml path '.',
             link_lref text path 'exhibition.item_link.lref',
             link      text path 'exhibition.item_link',
             status    text path 'exhibition.object_status/value[@lang="neutral"]') e
  loop
    v_exhibition := import.upsert_exhibition(g.grp);
    continue when v_exhibition is null;
    if g.link_id is null then
      raise warning 'upsert_object: object % exhibition % has no item_link; link skipped', v_id, v_exhibition;
      continue;
    end if;
    insert into museum.object_exhibition (object_exhibition_id, object_id, exhibition_id, status)
    values (g.link_id, v_id, v_exhibition, g.status)
    on conflict do nothing;
  end loop;
 
  -- Term joins.  upsert_term(id, label) creates the term if it is new and
  -- never touches the types a thesaurus load has set.
  insert into museum.object_material (object_id, term_id, part)
  select v_id, import.upsert_term(x.id, x.label), x.part
    from (select import.to_int(m.id) as id, m.label, import.to_int(m.part) as part
            from xmltable('/record/Material' passing p_xml columns
                   id text path 'material.lref', label text path 'material[1]',
                   part text path 'material.part[1]') m) x
   where x.id is not null
  on conflict do nothing;
 
  insert into museum.object_technique (object_id, term_id, part)
  select v_id, import.upsert_term(x.id, x.label), x.part
    from (select import.to_int(m.id) as id, m.label, import.to_int(m.part) as part
            from xmltable('/record/Technique' passing p_xml columns
                   id text path 'technique.lref', label text path 'technique[1]',
                   part text path 'technique.part[1]') m) x
   where x.id is not null
  on conflict do nothing;
 
  insert into museum.object_support (object_id, term_id, part)
  select v_id, import.upsert_term(x.id, x.label), x.part
    from (select import.to_int(m.id) as id, m.label, import.to_int(m.part) as part
            from xmltable('/record/Supports' passing p_xml columns
                   id text path 'support.lref', label text path 'support[1]',
                   part text path 'support.part[1]') m) x
   where x.id is not null
  on conflict do nothing;
 
  insert into museum.object_category (object_id, term_id)
  select v_id, import.upsert_term(x.id, x.label)
    from (select import.to_int(m.id) as id, m.label
            from xmltable('/record/Object_category' passing p_xml columns
                   id text path 'object_category.lref', label text path 'object_category[1]') m) x
   where x.id is not null
  on conflict do nothing;
 
  insert into museum.object_subject (object_id, term_id, subject_type, sort_order)
  select v_id, import.upsert_term(x.id, x.label), x.stype, x.n
    from (select m.n, import.to_int(m.id) as id, m.label, import.blank(m.stype) as stype
            from xmltable('/record/Content_subject' passing p_xml columns
                   n for ordinality, id text path 'content.subject.lref',
                   label text path 'content.subject[1]',
                   stype text path 'content.subject.type/value[@lang="neutral"]') m) x
   where x.id is not null
  on conflict do nothing;
 
  insert into museum.object_name (object_id, term_id)
  select v_id, import.upsert_term(x.id, x.label)
    from (select import.to_int(m.id) as id, m.label
            from xmltable('/record/Object_names' passing p_xml columns
                   id text path 'object_name.lref', label text path 'object_name[1]') m) x
   where x.id is not null
  on conflict do nothing;
 
  perform import.reindex_object(v_id);
  return v_id;
end $$;
