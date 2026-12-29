# Current work

## Database backup and errors
- [x] Apply the uploaded public schema and reference permission data safely.
- [x] Verify generated database types and fix remaining compilation errors.
- [x] Check sign-in screen, access isolation and a saved record with a temporary test account.
- [x] Import all 61 historical public records and verify row counts.
- [ ] Connect restored Dikza Shop data to the owner’s 0688129974 sign-in account after the owner registers it; direct Auth account import is refused.
- [ ] Restore original product photos and business logo when the owner supplies their files; the database backup contains only their paths.
- [x] Enable immediate phone/password sign-in without email confirmation with the owner’s explicit approval.


## Settings (selected priority)
- [x] Reuse saved business profile, location management, receipt preview, stock thresholds and notification preferences in clean Settings.
- [x] Verify ownership rules, saving, printing preview and mobile layout.
- [x] Add in-app owner alerts in Settings without external delivery; show device-sync limitations clearly.

## Remaining requested modules (waiting for priority after Settings)
- [ ] Units, brands and customer price groups with checkout integration.
- [ ] Cash-register shifts and cash reconciliation.
- [x] Your Plan & Account, support and confirmed account actions.

## Clean Settings interface
- [x] Remove the raw setting values, resolved scope list and development overlays from Settings.
- [x] Reuse existing profile, branch, receipt, stock and notification forms in six clean groups.
- [x] Add personal profile saving, preferred branch selection and confirmed sign-out actions.
- [x] Verify Settings in the running app, saved changes and mobile layout.
- [x] Connect Help & Support and Upgrade links to the supplied WhatsApp number.
- [ ] Privacy policy and version/build wait for actual content.
- [x] Implement the owner's transaction-reset rules and password-verified account deactivation safeguards.
- [ ] Offline sync/device lists, PIN/biometric lock, translations/themes, optional inventory field visibility and automated WhatsApp/SMS reminders require their own integrations; clearly unavailable, not simulated.
- [x] Verify admin-only transactional reset with exact-word and current-password verification; preserve shop setup/master records and zero product stock (the schema has no separate stock_levels table).
- [x] Verify protected account deactivation with immediate session cleanup using isolated accounts only; retained records are inaccessible, not physically erased.

## Mobile menus
- [x] Finish the mobile menu with expandable existing submenus; checked permitted menus, submenu navigation, active links, closing, 320px/390px phones and unchanged desktop navigation.
