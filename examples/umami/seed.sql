-- Two sites, three sessions and seven page views. The target site's name
-- and domain are bound from Umami's websiteCreate Cypress fixture.
INSERT INTO website (website_id, name, domain) VALUES
  (:'site', :'name', :'domain'),
  (:'other_site', 'Control site', 'control.example.invalid');

INSERT INTO session (session_id, website_id) VALUES
  ('00000000-0000-4000-8000-000000000011', :'site'),
  ('00000000-0000-4000-8000-000000000012', :'site'),
  ('00000000-0000-4000-8000-000000000013', :'other_site');

INSERT INTO website_event (event_id, website_id, session_id, created_at, url_path) VALUES
  ('00000000-0000-4000-8000-000000000101', :'site', '00000000-0000-4000-8000-000000000011', '2024-06-01 09:00:01+00', '/landing'),
  ('00000000-0000-4000-8000-000000000102', :'site', '00000000-0000-4000-8000-000000000011', '2024-06-01 09:59:59.999999+00', '/pricing'),
  ('00000000-0000-4000-8000-000000000103', :'site', '00000000-0000-4000-8000-000000000011', '2024-06-01 10:00:00+00', '/signup'),
  ('00000000-0000-4000-8000-000000000104', :'site', '00000000-0000-4000-8000-000000000012', '2024-06-01 09:30:00+00', '/help'),
  ('00000000-0000-4000-8000-000000000201', :'other_site', '00000000-0000-4000-8000-000000000013', '2024-06-01 09:05:00+00', '/other'),
  ('00000000-0000-4000-8000-000000000202', :'other_site', '00000000-0000-4000-8000-000000000013', '2024-06-01 09:45:00+00', '/other/next'),
  ('00000000-0000-4000-8000-000000000203', :'other_site', '00000000-0000-4000-8000-000000000013', NULL, '/missing-time');
