# Microsoft Entra ID sign-in

Employees sign in with their work account. Access is controlled in Entra by assigning a security group to the app.

## 1. Register the app in Entra

1. In **Entra ID > App registrations**, create an app for **accounts in this organizational directory only**.
2. Add a **Web** redirect URI: `https://<your DocuSeal host>/auth/entra/callback`. It must match the app URL set in DocuSeal.
3. In **Certificates & secrets**, create a client secret and note when it expires.
4. In **Token configuration**, add the optional **ID** token claim `email`.
5. In **Enterprise applications > your app > Properties**, set **Assignment required** to **Yes**.
   Without this, everyone in the tenant, including guests, can sign in.
6. In **Users and groups**, assign the security group. Members of nested groups are not included.
7. Grant admin consent for `openid`, `profile` and `email`.

## 2. Configure DocuSeal

| Variable | Value |
| --- | --- |
| `ENTRA_TENANT_ID` | Directory (tenant) ID |
| `ENTRA_CLIENT_ID` | Application (client) ID |
| `ENTRA_CLIENT_SECRET` | Client secret value |

Restart DocuSeal. The sign-in page then shows **Sign in with Microsoft**.

## How it works

- New users are created as members. Admins can change the role in **Settings > Users**.
- An existing user with the same email is linked on their first Microsoft sign-in and keeps their role and documents.
- Linked users can't sign in with a password or reset it, and DocuSeal's own two-factor step is skipped.
  Require MFA with a Conditional Access policy instead.
- Sessions last 12 hours. Someone removed from the group or disabled in Entra loses access when their session ends.
  To remove access immediately, also archive the user in DocuSeal.
- API and MCP tokens keep working until the user is archived. Only admins can create them.

## Recovering admin access

If Entra sign-in stops working, for example because the client secret expired, either:

- sign in with a local admin whose email doesn't match an Entra user, kept for this purpose, or
- remove the three `ENTRA_*` variables and restart, which restores password sign-in and password reset.
