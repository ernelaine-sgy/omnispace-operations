-- One-off (22 Dec 2026): masked names for ProGear's 80 history customers in OmniSpace's central database.
-- Run in the OmniSpace project (icoygxjegprsfnilrolq), SQL editor. Needs update 62.
--
-- Why: ProGear's history sales (orders PG-OPS-SALE-...) reached OmniSpace through the history package, not through
-- ProGear's live store link, so their customers (PSG-CUST-HIST-OP06B-81 to -160) never get a masked name from a sync.
-- The same customers and orders exist in ProGear's project "ProGear-Staging-v2": customer id N there is
-- PSG-CUST-HIST-OP06B-(N+73) here. That was checked order by order on 22 Dec 2026: for all 80 customers the order count
-- to 30 Nov 2026 and the first order number are identical in both databases.
-- The names were masked inside ProGear-Staging-v2 with the same rule the stores use (first letter of each word, one star
-- per remaining letter up to nine, at most five words). Only these masked forms are here; no real name was read or copied.
--
-- Safe to run twice: it only fills names that are empty, refuses to run unless exactly the 80 expected customers exist,
-- and the column's own check refuses anything that is not a masked name.
-- Undo: update core.dim_customer set display_name_masked = null where source_customer_id like 'PSG-CUST-HIST-OP06B-%';
begin;

create temp table hist_names (code text primary key, masked text not null) on commit drop;
insert into hist_names values
('PSG-CUST-HIST-OP06B-81', 'E**** N******'),
('PSG-CUST-HIST-OP06B-82', 'N*** J*****'),
('PSG-CUST-HIST-OP06B-83', 'B***** O*****'),
('PSG-CUST-HIST-OP06B-84', 'G*** U*'),
('PSG-CUST-HIST-OP06B-85', 'C***** G*****'),
('PSG-CUST-HIST-OP06B-86', 'D**** V*********'),
('PSG-CUST-HIST-OP06B-87', 'A***** A******'),
('PSG-CUST-HIST-OP06B-88', 'B***** O*****'),
('PSG-CUST-HIST-OP06B-89', 'T**** H********'),
('PSG-CUST-HIST-OP06B-90', 'G*** U*'),
('PSG-CUST-HIST-OP06B-91', 'H***** M******'),
('PSG-CUST-HIST-OP06B-92', 'M*** S*****'),
('PSG-CUST-HIST-OP06B-93', 'J**** T**'),
('PSG-CUST-HIST-OP06B-94', 'J**** T**'),
('PSG-CUST-HIST-OP06B-95', 'R**** B*******'),
('PSG-CUST-HIST-OP06B-96', 'F***** F*****'),
('PSG-CUST-HIST-OP06B-97', 'Q****** I*****'),
('PSG-CUST-HIST-OP06B-98', 'F***** F*****'),
('PSG-CUST-HIST-OP06B-99', 'L*** D******'),
('PSG-CUST-HIST-OP06B-100', 'R**** B*******'),
('PSG-CUST-HIST-OP06B-101', 'F***** F*****'),
('PSG-CUST-HIST-OP06B-102', 'K*** L*****'),
('PSG-CUST-HIST-OP06B-103', 'C***** G*****'),
('PSG-CUST-HIST-OP06B-104', 'Q****** I*****'),
('PSG-CUST-HIST-OP06B-105', 'G*** U*'),
('PSG-CUST-HIST-OP06B-106', 'B***** O*****'),
('PSG-CUST-HIST-OP06B-107', 'D**** V*********'),
('PSG-CUST-HIST-OP06B-108', 'J**** T**'),
('PSG-CUST-HIST-OP06B-109', 'P**** R****'),
('PSG-CUST-HIST-OP06B-110', 'K*** L*****'),
('PSG-CUST-HIST-OP06B-111', 'N*** J*****'),
('PSG-CUST-HIST-OP06B-112', 'R**** B*******'),
('PSG-CUST-HIST-OP06B-113', 'H***** M******'),
('PSG-CUST-HIST-OP06B-114', 'G*** U*'),
('PSG-CUST-HIST-OP06B-115', 'B***** O*****'),
('PSG-CUST-HIST-OP06B-116', 'Q****** I*****'),
('PSG-CUST-HIST-OP06B-117', 'F***** F*****'),
('PSG-CUST-HIST-OP06B-118', 'I*** E*******'),
('PSG-CUST-HIST-OP06B-119', 'O**** C*******'),
('PSG-CUST-HIST-OP06B-120', 'E**** N******'),
('PSG-CUST-HIST-OP06B-121', 'P**** R****'),
('PSG-CUST-HIST-OP06B-122', 'H***** M******'),
('PSG-CUST-HIST-OP06B-123', 'O**** C*******'),
('PSG-CUST-HIST-OP06B-124', 'T**** H********'),
('PSG-CUST-HIST-OP06B-125', 'T**** H********'),
('PSG-CUST-HIST-OP06B-126', 'C***** G*****'),
('PSG-CUST-HIST-OP06B-127', 'M*** S*****'),
('PSG-CUST-HIST-OP06B-128', 'P**** R****'),
('PSG-CUST-HIST-OP06B-129', 'S*** P******'),
('PSG-CUST-HIST-OP06B-130', 'I*** E*******'),
('PSG-CUST-HIST-OP06B-131', 'M*** S*****'),
('PSG-CUST-HIST-OP06B-132', 'O**** C*******'),
('PSG-CUST-HIST-OP06B-133', 'I*** E*******'),
('PSG-CUST-HIST-OP06B-134', 'R**** B*******'),
('PSG-CUST-HIST-OP06B-135', 'A***** A******'),
('PSG-CUST-HIST-OP06B-136', 'A***** A******'),
('PSG-CUST-HIST-OP06B-137', 'N*** J*****'),
('PSG-CUST-HIST-OP06B-138', 'I*** E*******'),
('PSG-CUST-HIST-OP06B-139', 'L*** D******'),
('PSG-CUST-HIST-OP06B-140', 'L*** D******'),
('PSG-CUST-HIST-OP06B-141', 'T**** H********'),
('PSG-CUST-HIST-OP06B-142', 'S*** P******'),
('PSG-CUST-HIST-OP06B-143', 'O**** C*******'),
('PSG-CUST-HIST-OP06B-144', 'K*** L*****'),
('PSG-CUST-HIST-OP06B-145', 'H***** M******'),
('PSG-CUST-HIST-OP06B-146', 'S*** P******'),
('PSG-CUST-HIST-OP06B-147', 'D**** V*********'),
('PSG-CUST-HIST-OP06B-148', 'C***** G*****'),
('PSG-CUST-HIST-OP06B-149', 'L*** D******'),
('PSG-CUST-HIST-OP06B-150', 'A***** A******'),
('PSG-CUST-HIST-OP06B-151', 'N*** J*****'),
('PSG-CUST-HIST-OP06B-152', 'E**** N******'),
('PSG-CUST-HIST-OP06B-153', 'P**** R****'),
('PSG-CUST-HIST-OP06B-154', 'Q****** I*****'),
('PSG-CUST-HIST-OP06B-155', 'E**** N******'),
('PSG-CUST-HIST-OP06B-156', 'S*** P******'),
('PSG-CUST-HIST-OP06B-157', 'K*** L*****'),
('PSG-CUST-HIST-OP06B-158', 'D**** V*********'),
('PSG-CUST-HIST-OP06B-159', 'M*** S*****'),
('PSG-CUST-HIST-OP06B-160', 'J**** T**');

do $$
declare n int;
begin
  select count(*) into n from core.dim_customer c join org.organization o using (org_key) join hist_names h on h.code = c.source_customer_id
   where o.org_code = 'PSG' and not c.is_unknown_member;
  if n <> 80 then raise exception 'expected the 80 ProGear history customers, found %; nothing changed', n; end if;
end $$;

update core.dim_customer c set display_name_masked = h.masked
  from hist_names h, org.organization o
 where o.org_key = c.org_key and o.org_code = 'PSG' and c.source_customer_id = h.code and c.display_name_masked is null;

select audit.write_event('customer.history_masked_names_added', 'core.dim_customer', 'PSG', null, 'success',
  jsonb_build_object('customers', 80, 'source', 'ProGear-Staging-v2, masked there'), 'system');

select count(*) as named_history_customers from core.dim_customer where source_customer_id like 'PSG-CUST-HIST-OP06B-%' and display_name_masked is not null;
commit;
