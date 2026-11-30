# Predictions League – multi-player site

A separate site from Ethan v Trevor. It has its own GitHub repo, its own Supabase database and its own web address. Nothing here can touch the Ethan v Trevor site.

**What players can do**
- sign up with an email, password and display name
- create leagues (each gets a 6-character invite code and a share link), and be in several leagues at once
- predict every Premier League and Boro game: 3 points for an exact score, 1 for the right result
- lock in each week's picks. Picks can't be changed after locking or after kick-off, and you only see other people's picks once you've both locked in (or the game has started)
- see a league table, charts (you against the league average and the leader), and the real Premier League table next to anyone's predicted version

**Admin (you):** enter scores for cup games, and add fixtures the weekly update doesn't cover. The admin email is set at the bottom of `supabase/schema.sql`.

**Cost:** £0 on the free plans. Supabase allows 2 free projects, so this one and Ethan v Trevor fit.

---

## 1. New Supabase project (5 min)
1. In Supabase, click **New project**. Name it `predictions-league`, choose the **London** region, then **Create**.
2. **SQL Editor > New query**: paste all of `supabase/schema.sql` and click **Run**. Then do the same with `supabase/seed.sql` (the season's fixtures and results so far, with no picks).
3. **Authentication > Sign In / Providers > Email**: switch **off "Confirm email"** and save.
   - Supabase's built-in email only sends a few emails an hour, so with this left on, new players get stuck. Turning it off lets people sign up straight away.
   - When the site grows, buy a domain (about £10 a year), set up a free **Resend** account, add it under **Authentication > Emails > SMTP Settings**, and switch confirmation back on.
4. **Authentication > URL Configuration**: set **Site URL** to your new site address from step 2 (you can come back and do this after step 2).
5. Copy the **Project URL** and the **Publishable key** (Project Settings > API Keys), and the **Secret key** (on the same page – keep it private).

## 2. New GitHub repo (5 min)
1. On GitHub, create a new **public** repo called `predictions-league`. Leave it empty.
2. Put these files in it. Either tell Claude it's created and it will push them, or drag in the **contents** of this folder (`docs`, `supabase`, `updater`, `.github`, `README.md`).
3. Edit `docs/config.js` and paste in the new project's **Project URL** and **Publishable key**.
4. Go to **Settings > Pages**: **Deploy from a branch**, branch **main**, folder **/docs**, then **Save**. Your address will be `https://footyman2026.github.io/predictions-league/`.
5. Go to **Settings > Secrets and variables > Actions** and add:
   - `SUPABASE_URL`: the **new** project's URL
   - `SUPABASE_SERVICE_KEY`: the **new** project's Secret key
   - `FOOTBALL_DATA_TOKEN`: the same football-data.org token as before
6. Go to **Actions > Weekly fixtures and results > Run workflow** and check it goes green.

## 3. Start playing
1. Open the site, click **Sign in**, enter your email (the admin one) and a password, then **Create account**. Pick a display name.
2. Click **Create or join a league**, name it, and **Create**.
3. Click **Copy invite link** and send it to people. When they open it and sign up, the league code is already filled in, and they just press **Join**.

---

## Good to know
- **Scores and fixtures:** every Sunday at 11pm the weekly update adds Premier League and Boro Championship games and fills in results. Cup games you add yourself with the **Add a fixture** form on the Picks tab (admin only).
- **Leagues:** whoever creates a league owns it and can delete it. Anyone can leave a league. Up to 500 players per league, and up to 10 leagues per owner.
- **Privacy:** players only see the names and picks of people who share a league with them. Email addresses are never shown.
- **Money:** keep it free to enter. Sponsored prizes are fine. Taking entry fees and paying out cash prizes can count as betting under the Gambling Act and need a licence.
- **Fixing things:** in Supabase **Table Editor** you can edit any fixture, score, pick, player or league.
