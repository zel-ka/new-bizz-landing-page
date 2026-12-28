import { createServerFn } from "@tanstack/react-start";
import { z } from "zod";
/** Name and phone are not proof of account ownership. Never reset from these alone. */
export const resetPasswordWithIdentity = createServerFn({ method: "POST" })
  .inputValidator((d: unknown) =>
    z.object({
      phone: z.string().min(9).max(20),
      fullName: z.string().min(2).max(120),
      newPassword: z.string().min(6).max(72),
    }).parse(d),
  )
  .handler(async () => ({
    ok: false as const,
    message: "Password recovery requires verified account ownership. Name and phone alone cannot reset your password.",
  }));
