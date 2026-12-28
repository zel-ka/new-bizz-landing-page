import { createFileRoute } from "@tanstack/react-router";

export const Route = createFileRoute("/")({
  head: () => ({
    meta: [
      { title: "new bizz" },
      { name: "description", content: "new bizz" },
      { property: "og:title", content: "new bizz" },
      { property: "og:description", content: "new bizz" },
      { property: "og:type", content: "website" },
      { name: "twitter:card", content: "summary" },
    ],
  }),
  component: Index,
});

function Index() {
  return (
    <main className="flex min-h-svh items-center justify-center bg-background px-6 text-foreground">
      <h1 className="text-center font-sans text-6xl font-semibold tracking-[-0.06em] sm:text-8xl">
        new bizz
      </h1>
    </main>
  );
}
