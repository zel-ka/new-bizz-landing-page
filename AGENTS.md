<!-- LOVABLE:BEGIN -->
> [!IMPORTANT]
> This project is connected to [Lovable](https://lovable.dev). Avoid rewriting
> published git history — force pushing, or rebasing/amending/squashing commits
> that are already pushed — as it rewrites history on Lovable's side and the
> user will likely lose their project history.
>
> Commits you push to the connected branch sync back to Lovable and show up in
> the editor, so keep the branch in a working state.
<!-- LOVABLE:END -->

- Keep sales PDF item layout in the shared renderer, fitting photos proportionally and paginating full specifications so preview and export stay identical.
- Apply database schema changes through Lovable Database migrations; keep imported business records out of source control and preserve owner IDs until account mapping is confirmed, to avoid exposing another owner's data.

- Keep destructive account actions in authenticated server functions with a current-password check and service-only atomic database operations; account closure deactivates tenant access rather than claiming physical erasure.
