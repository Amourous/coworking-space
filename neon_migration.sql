-- ============================================================
-- WorkingNest (coworking-space) - Neon migration
-- (Neon Auth / Better Auth + Data API)
-- Run in: Neon Console > SQL Editor (WorkingNest project,
-- production branch), AFTER enabling Neon Auth + Data API.
--
-- Adapted from supabase/schema.sql + seed.sql + egypt_prices.sql
-- + image patches + arab_translation.sql:
--   * Better Auth user ids are TEXT (JWT `sub`), not UUIDs, and
--     there is no auth.users table / signup trigger. The app
--     upserts its own profile row after sign-in instead.
--   * RLS uses auth.user_id() (text) instead of auth.uid().
--   * Policies are TO authenticated / TO anonymous and explicit
--     GRANTs are required for the Neon Data API.
--   * reservations/favorites user_id references profiles(id) so
--     PostgREST embeds (user:profiles(...)) work; profiles gains
--     an email column the admin dashboard already selects.
-- Safe to re-run: tables IF NOT EXISTS, policies dropped and
-- recreated, seed rows use explicit ids ON CONFLICT DO NOTHING,
-- price/image/translation updates are idempotent.
-- ============================================================

CREATE TABLE IF NOT EXISTS public.profiles (
    id TEXT PRIMARY KEY DEFAULT auth.user_id(),
    full_name TEXT,
    email TEXT,
    phone TEXT,
    role TEXT DEFAULT 'user' CHECK (role IN ('user', 'admin')),
    avatar_url TEXT,
    created_at TIMESTAMPTZ DEFAULT NOW(),
    updated_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.spaces (
    id SERIAL PRIMARY KEY,
    name TEXT NOT NULL,
    name_ar TEXT,
    type TEXT NOT NULL CHECK (type IN ('hot_desk', 'dedicated_desk', 'quiet_booth', 'meeting_room', 'collab_room', 'event_room', 'lounge')),
    description TEXT,
    description_ar TEXT,
    image_url TEXT,
    capacity INTEGER DEFAULT 1,
    price_hourly NUMERIC(10,2),
    price_daily NUMERIC(10,2),
    amenities JSONB DEFAULT '[]',
    labels JSONB DEFAULT '[]',
    is_available BOOLEAN DEFAULT TRUE,
    created_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.reservations (
    id SERIAL PRIMARY KEY,
    user_id TEXT NOT NULL DEFAULT auth.user_id() REFERENCES public.profiles(id) ON DELETE CASCADE,
    space_id INTEGER NOT NULL REFERENCES public.spaces(id) ON DELETE CASCADE,
    booking_date DATE NOT NULL,
    start_time TIME NOT NULL,
    end_time TIME NOT NULL,
    guests INTEGER DEFAULT 1,
    status TEXT DEFAULT 'upcoming' CHECK (status IN ('upcoming', 'active', 'completed', 'cancelled')),
    total_price NUMERIC(10,2),
    notes TEXT,
    created_at TIMESTAMPTZ DEFAULT NOW(),
    CONSTRAINT valid_times CHECK (start_time < end_time)
);

CREATE OR REPLACE FUNCTION public.check_booking_conflict() RETURNS trigger AS $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM public.reservations
        WHERE space_id = NEW.space_id
        AND booking_date = NEW.booking_date
        AND status IN ('upcoming', 'active')
        AND id != COALESCE(NEW.id, -1)
        AND (
            (NEW.start_time >= start_time AND NEW.start_time < end_time)
            OR (NEW.end_time > start_time AND NEW.end_time <= end_time)
            OR (NEW.start_time <= start_time AND NEW.end_time >= end_time)
        )
    ) THEN
        RAISE EXCEPTION 'Space is already booked during this time';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS prevent_double_booking ON public.reservations;
CREATE TRIGGER prevent_double_booking
BEFORE INSERT OR UPDATE ON public.reservations
FOR EACH ROW EXECUTE FUNCTION public.check_booking_conflict();

CREATE TABLE IF NOT EXISTS public.favorites (
    id SERIAL PRIMARY KEY,
    user_id TEXT NOT NULL DEFAULT auth.user_id() REFERENCES public.profiles(id) ON DELETE CASCADE,
    space_id INTEGER NOT NULL REFERENCES public.spaces(id) ON DELETE CASCADE,
    created_at TIMESTAMPTZ DEFAULT NOW(),
    UNIQUE (user_id, space_id)
);

CREATE TABLE IF NOT EXISTS public.cafeteria_items (
    id SERIAL PRIMARY KEY,
    name TEXT NOT NULL,
    name_ar TEXT,
    description TEXT,
    description_ar TEXT,
    category TEXT NOT NULL CHECK (category IN ('coffee', 'tea', 'cold_drinks', 'sandwiches', 'wraps', 'salads', 'pastries', 'snacks', 'desserts')),
    price NUMERIC(10,2) NOT NULL,
    image_url TEXT,
    is_available BOOLEAN DEFAULT TRUE,
    created_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.testimonials (
    id SERIAL PRIMARY KEY,
    author_name TEXT NOT NULL,
    author_role TEXT,
    content TEXT NOT NULL,
    rating INTEGER DEFAULT 5 CHECK (rating BETWEEN 1 AND 5),
    avatar_url TEXT,
    created_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.announcements (
    id SERIAL PRIMARY KEY,
    title TEXT NOT NULL,
    content TEXT,
    type TEXT DEFAULT 'info' CHECK (type IN ('info', 'promo', 'event')),
    is_active BOOLEAN DEFAULT TRUE,
    created_at TIMESTAMPTZ DEFAULT NOW()
);

ALTER TABLE public.profiles        ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.spaces          ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.reservations    ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.favorites       ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.cafeteria_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.testimonials    ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.announcements   ENABLE ROW LEVEL SECURITY;

-- Helper: is the signed-in user an admin? SECURITY DEFINER so
-- policies can check profiles without RLS recursion.
CREATE OR REPLACE FUNCTION public.is_admin() RETURNS BOOLEAN AS $$
    SELECT EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.user_id() AND role = 'admin');
$$ LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public;

DROP POLICY IF EXISTS "Public profiles are viewable by everyone" ON public.profiles;
DROP POLICY IF EXISTS "Users can insert own profile"              ON public.profiles;
DROP POLICY IF EXISTS "Users can update own profile"              ON public.profiles;
CREATE POLICY "Public profiles are viewable by everyone" ON public.profiles FOR SELECT TO authenticated, anonymous USING (TRUE);
CREATE POLICY "Users can insert own profile" ON public.profiles FOR INSERT TO authenticated WITH CHECK (auth.user_id() = id AND role = 'user');
CREATE POLICY "Users can update own profile" ON public.profiles FOR UPDATE TO authenticated USING (auth.user_id() = id) WITH CHECK (auth.user_id() = id AND (role = 'user' OR public.is_admin()));

DROP POLICY IF EXISTS "Spaces are viewable by everyone" ON public.spaces;
DROP POLICY IF EXISTS "Spaces are modifiable by admins" ON public.spaces;
CREATE POLICY "Spaces are viewable by everyone" ON public.spaces FOR SELECT TO authenticated, anonymous USING (TRUE);
CREATE POLICY "Spaces are modifiable by admins" ON public.spaces FOR ALL TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());

DROP POLICY IF EXISTS "Users can view own reservations"   ON public.reservations;
DROP POLICY IF EXISTS "Users can insert own reservations" ON public.reservations;
DROP POLICY IF EXISTS "Users can update own reservations" ON public.reservations;
CREATE POLICY "Users can view own reservations"   ON public.reservations FOR SELECT TO authenticated USING (auth.user_id() = user_id OR public.is_admin());
CREATE POLICY "Users can insert own reservations" ON public.reservations FOR INSERT TO authenticated WITH CHECK (auth.user_id() = user_id);
CREATE POLICY "Users can update own reservations" ON public.reservations FOR UPDATE TO authenticated USING (auth.user_id() = user_id OR public.is_admin()) WITH CHECK (auth.user_id() = user_id OR public.is_admin());

DROP POLICY IF EXISTS "Users view own favorites"   ON public.favorites;
DROP POLICY IF EXISTS "Users manage own favorites" ON public.favorites;
DROP POLICY IF EXISTS "Users delete own favorites" ON public.favorites;
CREATE POLICY "Users view own favorites"   ON public.favorites FOR SELECT TO authenticated USING (auth.user_id() = user_id);
CREATE POLICY "Users manage own favorites" ON public.favorites FOR INSERT TO authenticated WITH CHECK (auth.user_id() = user_id);
CREATE POLICY "Users delete own favorites" ON public.favorites FOR DELETE TO authenticated USING (auth.user_id() = user_id);

DROP POLICY IF EXISTS "Cafeteria viewable by everyone"    ON public.cafeteria_items;
DROP POLICY IF EXISTS "Cafeteria modifiable by admins"    ON public.cafeteria_items;
DROP POLICY IF EXISTS "Testimonials viewable by everyone" ON public.testimonials;
DROP POLICY IF EXISTS "Testimonials modifiable by admins" ON public.testimonials;
DROP POLICY IF EXISTS "Announcements viewable by everyone" ON public.announcements;
DROP POLICY IF EXISTS "Announcements modifiable by admins" ON public.announcements;
CREATE POLICY "Cafeteria viewable by everyone"     ON public.cafeteria_items FOR SELECT TO authenticated, anonymous USING (TRUE);
CREATE POLICY "Cafeteria modifiable by admins"     ON public.cafeteria_items FOR ALL TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());
CREATE POLICY "Testimonials viewable by everyone"  ON public.testimonials    FOR SELECT TO authenticated, anonymous USING (TRUE);
CREATE POLICY "Testimonials modifiable by admins"  ON public.testimonials    FOR ALL TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());
CREATE POLICY "Announcements viewable by everyone" ON public.announcements   FOR SELECT TO authenticated, anonymous USING (TRUE);
CREATE POLICY "Announcements modifiable by admins" ON public.announcements   FOR ALL TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());

GRANT SELECT, INSERT, UPDATE, DELETE ON public.profiles, public.spaces, public.reservations,
    public.favorites, public.cafeteria_items, public.testimonials, public.announcements
    TO authenticated;
GRANT SELECT ON public.profiles, public.spaces, public.cafeteria_items,
    public.testimonials, public.announcements TO anonymous;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_admin() TO authenticated, anonymous;

-- Seed (supabase/seed.sql, explicit ids)
-- SEED DATA FOR WORKNEST

-- Spaces
INSERT INTO public.spaces (id, name, type, description, image_url, capacity, price_hourly, price_daily, amenities, labels) VALUES
(1, 'Flex Desk A', 'hot_desk', 'Comfortable hot desk in the open plan area with natural light and ergonomic chair.', 'https://images.unsplash.com/photo-1524758631624-e2822e304c36?auto=format&fit=crop&w=800&q=80', 1, 3.00, 18.00, '["high_speed_wifi", "ergonomic_chair", "power_outlets"]', '["best_for_focus"]'),
(2, 'Flex Desk B', 'hot_desk', 'Standard hot desk near the community lounge.', 'https://images.unsplash.com/photo-1527192491265-7e15c55b1ed2?auto=format&fit=crop&w=800&q=80', 1, 3.00, 18.00, '["high_speed_wifi", "ergonomic_chair", "power_outlets"]', '[]'),
(3, 'Pro Desk', 'dedicated_desk', 'Your own dedicated desk with a lockable filing cabinet and 27-inch 4K monitor.', 'https://images.unsplash.com/photo-1593642632823-8f785ba67e45?auto=format&fit=crop&w=800&q=80', 1, 5.00, 30.00, '["high_speed_wifi", "ergonomic_chair", "power_outlets", "4k_monitor", "lockable_cabinet"]', '["premium"]'),
(4, 'Focus Pod 1', 'quiet_booth', 'Soundproof booth perfect for deep work or important video calls.', 'https://images.unsplash.com/photo-1593062096033-9a26b09da705?auto=format&fit=crop&w=800&q=80', 1, 4.00, 25.00, '["high_speed_wifi", "soundproof", "power_outlets", "adjustable_lighting"]', '["best_for_focus", "quiet_zone"]'),
(5, 'The Huddle', 'meeting_room', 'Small meeting room designed for quick syncs and brainstorming sessions.', 'https://images.unsplash.com/photo-1497366216548-37526070297c?auto=format&fit=crop&w=800&q=80', 6, 15.00, 90.00, '["high_speed_wifi", "whiteboard", "tv_screen", "coffee_service_optional"]', '["best_for_teams"]'),
(6, 'The Boardroom', 'meeting_room', 'Premium boardroom with high-end AV equipment for formal presentations.', 'https://images.unsplash.com/photo-1517502884422-41eaead166d4?auto=format&fit=crop&w=800&q=80', 12, 25.00, 150.00, '["high_speed_wifi", "projector", "whiteboard", "teleconferencing", "catering_optional"]', '["premium", "best_for_teams"]'),
(7, 'Synergy Lab', 'collab_room', 'Creative space with modular furniture and writable walls.', 'https://images.unsplash.com/photo-1531496730046-04952011b933?auto=format&fit=crop&w=800&q=80', 8, 20.00, 120.00, '["high_speed_wifi", "writable_walls", "modular_furniture", "brainstorming_kits"]', '["creative_zone"]'),
(8, 'The Studio', 'event_room', 'Large adaptable space suitable for workshops, seminars, and networking events.', 'https://images.unsplash.com/photo-1505373877841-8d25f7d46678?auto=format&fit=crop&w=800&q=80', 30, 40.00, 250.00, '["high_speed_wifi", "projector", "pa_system", "stage_area"]', '["events"]'),
(9, 'The Lounge', 'lounge', 'Casual seating area perfect for networking, reading, or taking a break.', 'https://images.unsplash.com/photo-1524178232363-1fb2b075b655?auto=format&fit=crop&w=800&q=80', 15, 0.00, 0.00, '["high_speed_wifi", "couches", "coffee_machine_nearby", "magazines"]', '["chill_zone"]')
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.cafeteria_items (id, name, description, category, price, image_url) VALUES
(1, 'Espresso', 'A rich and intense shot of pure coffee.', 'coffee', 2.20, 'https://images.unsplash.com/photo-1510591509098-f4fdc6d0fd24?auto=format&fit=crop&w=400&q=80'),
(2, 'Cappuccino', 'Classic Italian coffee with perfectly frothed milk.', 'coffee', 3.50, 'https://images.unsplash.com/photo-1534778101976-62847782c213?auto=format&fit=crop&w=400&q=80'),
(3, 'Iced Latte', 'Chilled espresso and milk over ice for hot study days.', 'coffee', 4.20, 'https://images.unsplash.com/photo-1517701604599-bb29b565090c?auto=format&fit=crop&w=400&q=80'),
(4, 'Green Tea', 'Refreshing and loaded with antioxidants.', 'tea', 2.50, 'https://images.unsplash.com/photo-1627435601361-ec25f5b1d0e5?auto=format&fit=crop&w=400&q=80'),
(5, 'Fresh Orange Juice', 'Squeezed to order.', 'cold_drinks', 3.90, 'https://images.unsplash.com/photo-1613478223719-2ab802602423?auto=format&fit=crop&w=400&q=80'),
(6, 'Sparkling Water', 'Chilled sparkling carbonated water.', 'cold_drinks', 2.00, 'https://images.unsplash.com/photo-1621263764928-df1444c5e859?auto=format&fit=crop&w=400&q=80'),
(7, 'Turkey Sandwich', 'Sliced turkey breast, Swiss cheese, and fresh greens on whole wheat artisan bread.', 'sandwiches', 5.90, 'https://images.unsplash.com/photo-1528735602780-2552fd46c7af?auto=format&fit=crop&w=400&q=80'),
(8, 'Veggie Wrap', 'Grilled peppers, hummus, and spinach wrapped in a whole grain tortilla.', 'wraps', 5.50, 'https://images.unsplash.com/photo-1528736235302-52922df5c122?auto=format&fit=crop&w=400&q=80'),
(9, 'Quinoa Salad', 'Nutritious mix of quinoa, cherry tomatoes, cucumbers, and lemon dressing.', 'salads', 6.50, 'https://images.unsplash.com/photo-1512621776951-a57141f2eefd?auto=format&fit=crop&w=400&q=80'),
(10, 'Chocolate Croissant', 'Flaky, buttery pastry filled with rich dark chocolate.', 'pastries', 2.80, 'https://images.unsplash.com/photo-1549903072-7e6e0d234271?auto=format&fit=crop&w=400&q=80'),
(11, 'Mixed Nuts', 'A healthy trail mix of almonds, cashews, and walnuts.', 'snacks', 3.50, 'https://images.unsplash.com/photo-1536591375315-1a850ca438b9?auto=format&fit=crop&w=400&q=80'),
(12, 'Vegan Brownie', 'Fudgy, dense, and completely plant-based sweet treat.', 'desserts', 3.20, 'https://images.unsplash.com/photo-1606313564200-e75d5e30476c?auto=format&fit=crop&w=400&q=80')
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.testimonials (id, author_name, author_role, content, rating, avatar_url) VALUES
(1, 'Sarah Jenkins', 'Freelance Designer', 'WorkNest changed the way I work. The atmosphere is vibrant, internet is blazing fast, and I love the focus pods when I have client meetings.', 5, 'https://images.unsplash.com/photo-1494790108377-be9c29b29330?auto=format&fit=crop&w=150&q=80'),
(2, 'Michael Chen', 'Startup Founder', 'We built our MVP mostly working from the Synergy Lab room here. Best investment we made to get the team out of the garage.', 5, 'https://images.unsplash.com/photo-1507003211169-0a1dd7228f2d?auto=format&fit=crop&w=150&q=80'),
(3, 'Elena Rodriguez', 'Computer Science Student', 'As a student, the hot desk pricing is perfect. I study better here than on campus, and the coffee is actually good!', 4, 'https://images.unsplash.com/photo-1438761681033-6461ffad8d80?auto=format&fit=crop&w=150&q=80')
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.announcements (id, title, content, type) VALUES
(1, 'Welcome to WorkNest!', 'We are officially open! Enjoy a 20% discount on all meeting room bookings this week.', 'promo'),
(2, 'Community Networking Night', 'Join us this Friday at 6pm in The Lounge for free pizza and networking.', 'event')
ON CONFLICT (id) DO NOTHING;

SELECT setval(pg_get_serial_sequence('public.spaces','id'), (SELECT MAX(id) FROM public.spaces));
SELECT setval(pg_get_serial_sequence('public.cafeteria_items','id'), (SELECT MAX(id) FROM public.cafeteria_items));
SELECT setval(pg_get_serial_sequence('public.testimonials','id'), (SELECT MAX(id) FROM public.testimonials));
SELECT setval(pg_get_serial_sequence('public.announcements','id'), (SELECT MAX(id) FROM public.announcements));


-- From supabase/egypt_prices.sql
-- Convert all prices from USD to EGP (Egyptian Pounds)
-- Approximate conversion: realistic Egyptian coworking market rates

-- SPACES: Update hourly and daily prices to EGP
UPDATE public.spaces SET price_hourly = 50, price_daily = 300 WHERE name = 'Flex Desk A';
UPDATE public.spaces SET price_hourly = 50, price_daily = 300 WHERE name = 'Flex Desk B';
UPDATE public.spaces SET price_hourly = 100, price_daily = 600 WHERE name = 'Pro Desk';
UPDATE public.spaces SET price_hourly = 75, price_daily = 450 WHERE name = 'Focus Pod 1';
UPDATE public.spaces SET price_hourly = 200, price_daily = NULL WHERE name = 'The Huddle';
UPDATE public.spaces SET price_hourly = 400, price_daily = NULL WHERE name = 'The Boardroom';
UPDATE public.spaces SET price_hourly = 300, price_daily = NULL WHERE name = 'Synergy Lab';
UPDATE public.spaces SET price_hourly = 600, price_daily = NULL WHERE name = 'The Studio';
UPDATE public.spaces SET price_hourly = NULL, price_daily = 0 WHERE name = 'The Lounge';

-- CAFETERIA: Update prices to EGP
UPDATE public.cafeteria_items SET price = 35 WHERE name = 'Espresso';
UPDATE public.cafeteria_items SET price = 55 WHERE name = 'Cappuccino';
UPDATE public.cafeteria_items SET price = 65 WHERE name = 'Iced Latte';
UPDATE public.cafeteria_items SET price = 40 WHERE name = 'Green Tea';
UPDATE public.cafeteria_items SET price = 60 WHERE name = 'Fresh Orange Juice';
UPDATE public.cafeteria_items SET price = 30 WHERE name = 'Sparkling Water';
UPDATE public.cafeteria_items SET price = 95 WHERE name = 'Turkey Sandwich';
UPDATE public.cafeteria_items SET price = 85 WHERE name = 'Veggie Wrap';
UPDATE public.cafeteria_items SET price = 100 WHERE name = 'Quinoa Salad';
UPDATE public.cafeteria_items SET price = 45 WHERE name = 'Chocolate Croissant';
UPDATE public.cafeteria_items SET price = 55 WHERE name = 'Mixed Nuts';
UPDATE public.cafeteria_items SET price = 50 WHERE name = 'Vegan Brownie';


-- From supabase/fix_images.sql
-- Fix broken Unsplash images in the cafeteria
UPDATE public.cafeteria_items SET image_url = 'https://images.unsplash.com/photo-1510591509098-f4fdc6d0fd24?auto=format&fit=crop&w=400&q=80' WHERE name = 'Espresso';
UPDATE public.cafeteria_items SET image_url = 'https://images.unsplash.com/photo-1517701604599-bb29b565090c?auto=format&fit=crop&w=400&q=80' WHERE name = 'Iced Latte';
UPDATE public.cafeteria_items SET image_url = 'https://images.unsplash.com/photo-1613478223719-2ab802602423?auto=format&fit=crop&w=400&q=80' WHERE name = 'Fresh Orange Juice';
UPDATE public.cafeteria_items SET image_url = 'https://images.unsplash.com/photo-1621263764928-df1444c5e859?auto=format&fit=crop&w=400&q=80' WHERE name = 'Sparkling Water';
UPDATE public.cafeteria_items SET image_url = 'https://images.unsplash.com/photo-1528736235302-52922df5c122?auto=format&fit=crop&w=400&q=80' WHERE name = 'Veggie Wrap';
UPDATE public.cafeteria_items SET image_url = 'https://images.unsplash.com/photo-1549903072-7e6e0d234271?auto=format&fit=crop&w=400&q=80' WHERE name = 'Chocolate Croissant';
UPDATE public.cafeteria_items SET image_url = 'https://images.unsplash.com/photo-1536591375315-1a850ca438b9?auto=format&fit=crop&w=400&q=80' WHERE name = 'Mixed Nuts';


-- From supabase/exact_images_patch.sql
-- Precise, accurate image mapping patch
-- These connect to the 100% accurate pictures we just generated locally!

-- CAFETERIA FIXES
UPDATE public.cafeteria_items SET image_url = '/images/accurate_croissant_1775724980019.png' WHERE name = 'Chocolate Croissant';
UPDATE public.cafeteria_items SET image_url = '/images/accurate_espresso_1775725212801.png' WHERE name = 'Espresso';
UPDATE public.cafeteria_items SET image_url = '/images/accurate_wrap_1775725292467.png' WHERE name = 'Veggie Wrap';
UPDATE public.cafeteria_items SET image_url = '/images/accurate_nuts_1775725340255.png' WHERE name = 'Mixed Nuts';

-- SPACES FIXES
UPDATE public.spaces SET image_url = '/images/accurate_huddle_1775725672262.png' WHERE name = 'The Huddle';
UPDATE public.spaces SET image_url = 'https://images.unsplash.com/photo-1510505187635-c3f915729fb1?auto=format&fit=crop&w=800&q=80' WHERE name = 'Synergy Lab';
UPDATE public.spaces SET image_url = 'https://images.unsplash.com/photo-1497366216548-37526070297c?auto=format&fit=crop&w=800&q=80' WHERE name = 'Focus Pod 1';


-- From supabase/final_image_patch.sql
-- Final patch to swap out the last unreliable Unsplash links for ultra-stable Pexels images
UPDATE public.spaces 
SET image_url = 'https://images.pexels.com/photos/3183150/pexels-photo-3183150.jpeg?auto=compress&cs=tinysrgb&w=800' 
WHERE name = 'Synergy Lab';

UPDATE public.cafeteria_items 
SET image_url = 'https://images.pexels.com/photos/3223494/pexels-photo-3223494.jpeg?auto=compress&cs=tinysrgb&w=400' 
WHERE name = 'Chocolate Croissant';

UPDATE public.cafeteria_items 
SET image_url = 'https://images.pexels.com/photos/302899/pexels-photo-302899.jpeg?auto=compress&cs=tinysrgb&w=400' 
WHERE name = 'Espresso';

UPDATE public.cafeteria_items 
SET image_url = 'https://images.pexels.com/photos/5928811/pexels-photo-5928811.jpeg?auto=compress&cs=tinysrgb&w=400' 
WHERE name = 'Mixed Nuts';


-- From supabase/synergy_patch.sql
UPDATE public.spaces SET image_url = '/images/synergy_lab.jpg' WHERE name = 'Synergy Lab';


-- From supabase/arab_translation.sql
-- adding arabic translations for cafeteria and spaces
ALTER TABLE public.cafeteria_items ADD COLUMN IF NOT EXISTS name_ar text;
ALTER TABLE public.cafeteria_items ADD COLUMN IF NOT EXISTS description_ar text;

-- Cafeteria items Arabic translation
UPDATE public.cafeteria_items SET name_ar = 'إسبريسو', description_ar = 'إسبريسو غني ومكثف يقدم لك دفعة قوية من الطاقة.' WHERE name = 'Espresso';
UPDATE public.cafeteria_items SET name_ar = 'كابتشينو', description_ar = 'إسبريسو كلاسيكي مع حليب مبخر ورغوة غنية وحريرية.' WHERE name = 'Cappuccino';
UPDATE public.cafeteria_items SET name_ar = 'لاتيه مثلج', description_ar = 'إسبريسو ناعم مع حليب بارد وثلج، مثالي لأيام الحر.' WHERE name = 'Iced Latte';
UPDATE public.cafeteria_items SET name_ar = 'شاي أخضر', description_ar = 'شاي أخضر عضوي مهدئ، غني بمضادات الأكسدة للتركيز.' WHERE name = 'Green Tea';
UPDATE public.cafeteria_items SET name_ar = 'عصير برتقال طازج', description_ar = 'عصير برتقال معصور طازجاً، مليء بفيتامين سي.' WHERE name = 'Fresh Orange Juice';
UPDATE public.cafeteria_items SET name_ar = 'مياه غازية', description_ar = 'مياه معدنية غازية منعشة.' WHERE name = 'Sparkling Water';
UPDATE public.cafeteria_items SET name_ar = 'ساندويتش ديك رومي', description_ar = 'ديك رومي مشوي مع جبن سويسري، خس، ومايونيز محضر بخبرة.' WHERE name = 'Turkey Sandwich';
UPDATE public.cafeteria_items SET name_ar = 'راب خضار', description_ar = 'راب صحي مع حمص، خضروات مشوية، وتتبيلة منعشة.' WHERE name = 'Veggie Wrap';
UPDATE public.cafeteria_items SET name_ar = 'سلطة كينوا', description_ar = 'سلطة خفيفة ومغذية مع كينوا، طماطم كرزية، وصلصة ليمون.' WHERE name = 'Quinoa Salad';
UPDATE public.cafeteria_items SET name_ar = 'كرواسون شوكولاتة', description_ar = 'معجنات فرنسية هشة محشوة بشوكولاتة داكنة غنية.' WHERE name = 'Chocolate Croissant';
UPDATE public.cafeteria_items SET name_ar = 'مكسرات مشكلة', description_ar = 'تشكيلة من المكسرات المحمصة لتزويدك بالطاقة طوال اليوم.' WHERE name = 'Mixed Nuts';
UPDATE public.cafeteria_items SET name_ar = 'براوني نباتي', description_ar = 'براوني شوكولاتة غني ومميز، خالٍ من المنتجات الحيوانية.' WHERE name = 'Vegan Brownie';

-- Add Arabic to Spaces
ALTER TABLE public.spaces ADD COLUMN IF NOT EXISTS name_ar text;
ALTER TABLE public.spaces ADD COLUMN IF NOT EXISTS description_ar text;

UPDATE public.spaces SET name_ar = 'مكتب مشترك أ', description_ar = 'مساحة عمل مفتوحة في طابقنا الرئيسي. ممتازة للعمل الفردي والتشبيك. تتوفر خزائن يومية.' WHERE name = 'Flex Desk A';
UPDATE public.spaces SET name_ar = 'مكتب مشترك ب', description_ar = 'مساحة عمل مفتوحة بجوار النوافذ الكبيرة. ممتازة للعمل الفردي والتشبيك.' WHERE name = 'Flex Desk B';
UPDATE public.spaces SET name_ar = 'مكتب مخصص احترافي', description_ar = 'مكتبك الخاص بك فقط طوال أيام الأسبوع. يحتوي على مكتب أوتوماتيكي قابل للتعديل وخزانة أدراج مؤمنة وشاشة 27 بوصة.' WHERE name = 'Pro Desk';
UPDATE public.spaces SET name_ar = 'كابينة التركيز ١', description_ar = 'كابينة عازلة للصوت ومجهزة بتهوية للتركيز العميق والمكالمات الخاصة الهامة.' WHERE name = 'Focus Pod 1';
UPDATE public.spaces SET name_ar = 'غرفة اجتماعات هادل', description_ar = 'غرفة اجتماعات مثالية لفرق صغيرة. تحتوي على شاشة عرض 55 بوصة ولوح كتابة.' WHERE name = 'The Huddle';
UPDATE public.spaces SET name_ar = 'قاعة مجلس الإدارة', description_ar = 'قاعة اجتماعات متميزة مصممة لللقاءات مع العملاء. مجهزة بأعلى مستوى من تقنيات الاتصال المرئي.' WHERE name = 'The Boardroom';
UPDATE public.spaces SET name_ar = 'مختبر التعاون', description_ar = 'غرفة اجتماعات إبداعية مع أرائك، وكراسي مريحة، وألواح كتابة في كل مكان لجلسات العصف الذهني.' WHERE name = 'Synergy Lab';
UPDATE public.spaces SET name_ar = 'الاستوديو', description_ar = 'مساحة مفتوحة للفعاليات، ورش العمل، والإطلاقات. يمكن تشكيلها بطرق متعددة. يشمل نظام صوت كامل.' WHERE name = 'The Studio';
UPDATE public.spaces SET name_ar = 'الاستراحة', description_ar = 'منطقة مريحة بأرائك وقهوة للاسترخاء بين جلسات العمل المكثفة.' WHERE name = 'The Lounge';

