import { createFileRoute } from "@tanstack/react-router";
import { z } from "zod";
import { AdminPage } from "@/components/admin/admin-workspace";

export const Route = createFileRoute("/_authenticated/m/admin/settings")({
  validateSearch: z.object({
    section: z.string().optional(),
    locationsPage: z.number().optional(),
    stockPage: z.number().optional(),
    stockSearch: z.string().optional(),
  }),
  head: () => ({ meta: [
    { title: "Settings — Bizz" },
    { name: "description", content: "Manage your shop, receipts, stock alerts and account settings." },
    { property: "og:title", content: "Settings — Bizz" },
    { property: "og:description", content: "Manage your shop, receipts, stock alerts and account settings." },
    { property: "og:type", content: "website" },
    { name: "twitter:card", content: "summary" },
  ] }),
  component: () => <AdminPage section="settings" />,
});
