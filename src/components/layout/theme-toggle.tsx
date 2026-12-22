import { Moon, Sun } from "lucide-react"

import { useTheme } from "@/app/theme-provider"
import { Button } from "@/components/ui/button"

export function ThemeToggle() {
  const { theme, toggleTheme, colorTheme, toggleColorTheme } = useTheme()
  const nextTheme = theme === "dark" ? "light" : "dark"
  const nextColorTheme = colorTheme === "green" ? "Basis Blue" : "Green"

  return (
    <div className="flex items-center gap-1">
      <Button
        aria-label={`Switch to ${nextColorTheme} color theme`}
        onClick={toggleColorTheme}
        size="sm"
        title={`Switch to ${nextColorTheme} color theme`}
        variant="ghost"
      >
        <span
          aria-hidden="true"
          className="mr-1 inline-flex size-3 rounded-full border border-current/20"
          style={{ background: colorTheme === "green" ? "#38BDF8" : "#16A34A" }}
        />
        <span className="hidden sm:inline">{nextColorTheme}</span>
      </Button>
      <Button
        aria-label={`Switch to ${nextTheme} mode`}
        onClick={toggleTheme}
        size="icon"
        title={`Switch to ${nextTheme} mode`}
        variant="ghost"
      >
        {theme === "dark" ? <Sun aria-hidden="true" className="size-4" /> : <Moon aria-hidden="true" className="size-4" />}
      </Button>
    </div>
  )
}
