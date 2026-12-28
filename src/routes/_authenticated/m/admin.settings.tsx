import { createFileRoute } from "@tanstack/react-router";
import { z } from "zod";
import { AdminPage } from "@/components/admin/admin-workspace";

export const Route = createFileRoute("/_authenticated/m/admin/settings")({
  validateSearch: z.object({
    locationsPage: z.number().optional(),
    stockPage: z.number().optional(),
    stockSearch: z.string().optional(),
  }),
  component: () => <AdminPage section="settings" />,
});
