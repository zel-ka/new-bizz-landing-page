import { useState } from "react";
import { Link, useRouterState } from "@tanstack/react-router";
import { LayoutGrid, ShoppingCart, Package, Wallet, Users, UserRound, ShieldCheck, Landmark, BarChart3, Settings, Home, ChevronRight, type LucideIcon } from "lucide-react";
import { Sheet, SheetContent, SheetHeader, SheetTitle, SheetDescription, SheetTrigger } from "@/components/ui/sheet";
import { Accordion, AccordionItem, AccordionTrigger, AccordionContent } from "@/components/ui/accordion";
import { useBusinessScope } from "@/components/business-scope-provider";
import { MODULE_REGISTRY } from "@/lib/business-scope";

const ICONS: Record<string, LucideIcon> = { dashboard: Home, sales: ShoppingCart, crm: UserRound, inventory: Package, finance: Wallet, compliance: ShieldCheck, tax: Landmark, employees: Users, reports: BarChart3, admin: Settings };
const EXTRA_ITEMS: Record<string, { name: string; route: string }[]> = {
  admin: [
    { name: "Users", route: "/m/admin/users" },
    { name: "Roles", route: "/m/admin/roles" },
    { name: "Settings", route: "/m/admin/settings" },
    { name: "Activity Logs", route: "/m/admin/activity-logs" },
    { name: "Security", route: "/m/admin/security" },
  ],
  reports: [{ name: "Monthly Business Performance", route: "/m/business-performance" }],
};

export function MobileMenu({ compact = false }: { compact?: boolean }) {
  const [open, setOpen] = useState(false);
  const [expanded, setExpanded] = useState<string>("");
  const pathname = useRouterState({ select: (state) => state.location.pathname });
  const { moduleAllowed, routeVerdict, loading } = useBusinessScope();
  const modules = MODULE_REGISTRY.filter((item) => loading || moduleAllowed(item.key));
  const allowed = (route: string) => loading || routeVerdict(route).verdict?.allowed !== false;
  const activeModule = modules.find((item) => pathname === item.route || pathname.startsWith(item.route + "/"));

  return <Sheet open={open} onOpenChange={(value) => { setOpen(value); if (value) setExpanded(activeModule?.key ?? ""); }}>
    <SheetTrigger asChild>
      <button type="button" aria-label="Menu" className={compact ? "grid h-10 w-10 shrink-0 place-items-center rounded-xl border border-sidebar-border bg-sidebar-accent text-sidebar-accent-foreground lg:hidden" : "flex flex-1 flex-col items-center gap-1 pt-0.5"}>
        <span className={compact ? "" : "grid h-11 w-11 place-items-center rounded-2xl text-primary"}><LayoutGrid className="h-5 w-5" /></span>
        {!compact && <span className="text-[10px] font-medium text-primary">Menu</span>}
      </button>
    </SheetTrigger>
    <SheetContent side="left" className="flex h-dvh w-[92vw] max-w-sm flex-col border-sidebar-border bg-sidebar p-0 text-sidebar-foreground [&>button]:text-sidebar-foreground">
      <SheetHeader className="shrink-0 border-b border-sidebar-border px-5 pb-5 pt-6 text-left">
        <SheetTitle className="flex items-center gap-3 text-sidebar-foreground"><span className="grid h-10 w-10 place-items-center rounded-xl bg-sidebar-accent text-primary"><LayoutGrid className="h-5 w-5" /></span>Menu</SheetTitle>
        <SheetDescription className="text-sidebar-foreground/60">Choose a menu to see its submenus.</SheetDescription>
      </SheetHeader>
      <nav aria-label="Mobile menus" className="min-h-0 flex-1 overflow-y-auto overscroll-contain px-4 py-4" style={{ paddingBottom: "calc(1rem + env(safe-area-inset-bottom))" }}>
        <Accordion type="single" collapsible value={expanded} onValueChange={setExpanded} className="space-y-2">
          {modules.map((item) => {
            const Icon = ICONS[item.key] ?? LayoutGrid;
            const children = [...item.features.flatMap((feature) => feature.route ? [{ name: feature.name, route: feature.route }] : []), ...(EXTRA_ITEMS[item.key] ?? [])].filter((child) => allowed(child.route));
            const active = activeModule?.key === item.key;
            const icon = <span className="grid h-10 w-10 shrink-0 place-items-center rounded-xl bg-sidebar-accent text-primary"><Icon className="h-5 w-5" /></span>;
            if (!children.length) return <Link key={item.key} to={item.route} onClick={() => setOpen(false)} aria-current={active ? "page" : undefined} className="flex min-h-14 items-center gap-3 rounded-2xl border border-sidebar-border px-3 py-2 text-sm font-semibold hover:bg-sidebar-accent">{icon}<span className="min-w-0 flex-1">{item.name}</span><ChevronRight className="h-4 w-4 shrink-0" /></Link>;
            return <AccordionItem key={item.key} value={item.key} className={`overflow-hidden rounded-2xl border ${active ? "border-primary/40 bg-sidebar-accent/50" : "border-sidebar-border"}`}>
              <AccordionTrigger className="gap-3 px-3 py-2 hover:bg-sidebar-accent hover:no-underline [&>svg]:text-sidebar-foreground/60">{icon}<span className="min-w-0 flex-1"><span className="block font-semibold">{item.name}</span><span className="text-xs font-normal text-sidebar-foreground/50">{children.length} submenus</span></span></AccordionTrigger>
              <AccordionContent className="px-3 pb-3">
                <div className="space-y-1 border-t border-sidebar-border pt-2">
                  <Link to={item.route} onClick={() => setOpen(false)} className="flex min-h-11 items-center justify-between gap-2 rounded-xl px-3 text-xs font-semibold text-primary hover:bg-sidebar-accent">Open {item.name}<ChevronRight className="h-4 w-4 shrink-0" /></Link>
                  {children.map((child) => <Link key={child.route} to={child.route} search={child.route.endsWith("/reports") || child.route.endsWith("/analytics") || child.route.endsWith("/overview") ? { days: 30 } : {}} onClick={() => setOpen(false)} aria-current={pathname === child.route ? "page" : undefined} className={`flex min-h-11 items-center justify-between gap-3 rounded-xl px-3 py-2 text-sm transition hover:bg-sidebar-accent ${pathname === child.route ? "bg-sidebar-accent font-semibold text-primary" : "text-sidebar-foreground/80"}`}><span className="min-w-0">{child.name}</span><ChevronRight className="h-4 w-4 shrink-0" /></Link>)}
                </div>
              </AccordionContent>
            </AccordionItem>;
          })}
        </Accordion>
      </nav>
    </SheetContent>
  </Sheet>;
}