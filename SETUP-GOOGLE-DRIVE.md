# Google Drive setup (one time, ~5 minutes)

Google only lets an app browse your Drive with an OAuth client ID that you register yourself. It's free.

1. Go to https://console.cloud.google.com and create a new project (any name, e.g. "Reader").
2. **APIs & Services → Library** → search **Google Drive API** → **Enable**.
3. **APIs & Services → OAuth consent screen** (Google Auth Platform):
   - User type: **External**
   - App name: anything, support email: yours
   - **Audience / Test users** → add your own Gmail address
   - Leave it in **Testing** mode (no verification needed for you as a test user).
4. **APIs & Services → Credentials → Create credentials → OAuth client ID**:
   - Application type: **iOS**
   - Bundle ID: `com.jeckhartt.reader` (if your signer changes the bundle ID, it still works — Google doesn't check it for this flow)
5. Copy the **Client ID** (ends in `.apps.googleusercontent.com`).
6. In Reader: **+ → Google Drive** (or Settings → Google Drive), paste the client ID, tap **Sign in with Google**.

Google will warn that the app is unverified — tap **Continue**. That's expected for a personal client ID.
In Testing mode Google expires the sign-in after 7 days; just sign in again when asked.
