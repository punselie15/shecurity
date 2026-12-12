# Circles v4 (messages): what to run (once)

1. **Database**: open Supabase, project "shecurity", SQL editor, paste all of `backend/circles-v4.sql`, Run.
   It is safe to run twice, and it needs `circles-v3.sql` to have been run before it.
   It adds messages between people in each other's circle, stops two small circles from having
   the same name, and lets an invite link say who sent it.
2. **Push function** (so a new message shows as a notification): in Supabase, Edge Functions,
   open `notify`, replace its code with `backend/notify-function.ts`, Deploy.

Until step 1 is done the app simply shows no messages; everything else keeps working.
Until step 2 is done messages arrive in the app, but without a notification.

Notifications for messages go to web push and iPhones. Android phones get them once the Android
app has a quiet notification channel (it tells the app through `ShecurityNative.quietPush()`);
until then they are skipped there, because the current Android app rings every push like an alarm.
