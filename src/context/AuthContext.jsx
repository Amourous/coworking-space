import { createContext, useContext, useEffect, useRef, useState } from 'react';
import { supabase } from '../lib/supabase';

const AuthContext = createContext({});

export const useAuth = () => useContext(AuthContext);

const authName = (authUser) =>
  authUser?.user_metadata?.full_name ||
  authUser?.user_metadata?.name ||
  authUser?.name ||
  null;

export const AuthProvider = ({ children }) => {
  const [user, setUser] = useState(null);
  const [profile, setProfile] = useState(null);
  const [session, setSession] = useState(null);
  const [loading, setLoading] = useState(true);
  const profileForRef = useRef(null);

  const fetchProfile = async (authUser, nameOverride = null) => {
    if (!authUser) return null;
    // Avoid duplicate fetches when signIn and onAuthStateChange
    // both fire for the same user.
    if (profileForRef.current === authUser.id) return null;
    profileForRef.current = authUser.id;
    try {
      const { data, error } = await supabase
        .from('profiles')
        .select('*')
        .eq('id', authUser.id)
        .single();

      if (!error && data) {
        // Backfill the name if the profile row was created
        // before the auth user carried one.
        const name = nameOverride || authName(authUser);
        if (!data.full_name && name) {
          const { data: updated } = await supabase
            .from('profiles')
            .update({ full_name: name, email: authUser.email || data.email })
            .eq('id', authUser.id)
            .select()
            .single();
          setProfile(updated || { ...data, full_name: name });
        } else {
          setProfile(data);
        }
        return data;
      }

      // Neon Auth has no auth.users signup trigger (the old
      // Supabase schema created the profile row in Postgres),
      // so create the profile on first sign-in instead.
      const { data: created, error: insertError } = await supabase
        .from('profiles')
        .insert({
          id: authUser.id,
          full_name: nameOverride || authName(authUser),
          email: authUser.email || null,
        })
        .select()
        .single();

      if (insertError) throw insertError;
      setProfile(created);
      return created;
    } catch (error) {
      console.error('Error fetching profile:', error);
      profileForRef.current = null;
      return null;
    } finally {
      setLoading(false);
    }
  };

  // Apply a session to state immediately. Neon Auth's
  // onAuthStateChange does not reliably fire after
  // signInWithPassword/signOut in this client, which left the
  // UI stuck on /login with a stale header until reload — so
  // signIn/signUp/signOut update state themselves and the
  // listener is only a backup.
  const applySession = (nextSession, nameOverride = null) => {
    setSession(nextSession ?? null);
    setUser(nextSession?.user ?? null);
    if (nextSession?.user) {
      return fetchProfile(nextSession.user, nameOverride);
    }
    profileForRef.current = null;
    setProfile(null);
    setLoading(false);
    return Promise.resolve(null);
  };

  useEffect(() => {
    supabase.auth.getSession()
      .then(({ data: { session } }) => applySession(session))
      .catch((err) => {
        console.error('Session check failed:', err);
        setLoading(false);
      });

    const { data: { subscription } } = supabase.auth.onAuthStateChange(
      (_event, nextSession) => {
        // Ignore stale listener events that contradict a
        // session we just applied ourselves.
        setSession((current) => {
          if (!nextSession && current) return current;
          return nextSession ?? null;
        });
        if (nextSession?.user) {
          setUser(nextSession.user);
          fetchProfile(nextSession.user);
        }
      }
    );

    return () => subscription.unsubscribe();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  const signUp = async (email, password, fullName) => {
    const { data, error } = await supabase.auth.signUp({
      email,
      password,
      // Better Auth's native field is `name`; the Supabase-style
      // options.data is kept for compatibility. The adapter may
      // drop both, so fullName is also passed through to profile
      // creation below — the greeting reads profiles.full_name.
      name: fullName,
      options: { data: { full_name: fullName, name: fullName } },
    });
    if (error) throw error;
    if (data?.session) {
      await applySession(data.session, fullName);
    } else if (data?.user) {
      // Session may exist even if not returned; check once.
      const { data: sessionData } = await supabase.auth.getSession();
      if (sessionData?.session) await applySession(sessionData.session, fullName);
    }
    return data;
  };

  const signIn = async (email, password) => {
    const { data, error } = await supabase.auth.signInWithPassword({
      email,
      password,
    });
    if (error) throw error;
    let nextSession = data?.session ?? null;
    if (!nextSession) {
      const { data: sessionData } = await supabase.auth.getSession();
      nextSession = sessionData?.session ?? null;
    }
    if (nextSession) {
      await applySession(nextSession);
    } else if (data?.user) {
      setUser(data.user);
      await fetchProfile(data.user);
    }
    return data;
  };

  const signOut = async () => {
    try {
      const { error } = await supabase.auth.signOut();
      if (error) throw error;
    } finally {
      // Clear local state even if the listener never fires.
      profileForRef.current = null;
      setSession(null);
      setUser(null);
      setProfile(null);
      setLoading(false);
    }
  };

  return (
    <AuthContext.Provider value={{ user, profile, session, loading, signUp, signIn, signOut }}>
      {!loading && children}
    </AuthContext.Provider>
  );
};
