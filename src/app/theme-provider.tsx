import { createContext, useContext, useLayoutEffect, useState, type PropsWithChildren } from "react"

export type Theme = "light" | "dark"
export type ColorTheme = "green" | "basis-blue"

interface ThemeContextValue {
  theme: Theme
  setTheme: (theme: Theme) => void
  toggleTheme: () => void
}

const ThemeContext = createContext<ThemeContextValue>({ theme: "light", setTheme: () => undefined, toggleTheme: () => undefined })
const STORAGE_KEY = "basis-theme"
const LEGACY_STORAGE_KEY = "stockpilot-theme"
const COLOR_THEME_STORAGE_KEY = "basis-color-theme"

function readStoredTheme(): Theme {
  try {
    const savedTheme = window.localStorage.getItem(STORAGE_KEY) ?? window.localStorage.getItem(LEGACY_STORAGE_KEY)
    return savedTheme === "dark" ? "dark" : "light"
  } catch {
    return "light"
  }
}

export function ThemeProvider({ children }: PropsWithChildren) {
  const [theme, setTheme] = useState<Theme>(readStoredTheme)

  useLayoutEffect(() => {
    const root = document.documentElement
    root.classList.toggle("dark", theme === "dark")
    root.style.colorScheme = theme
    try {
      window.localStorage.setItem(STORAGE_KEY, theme)
    } catch {
      // The active theme still works for this session when storage is unavailable.
    }
  }, [theme, colorTheme])

  return (
    <ThemeContext.Provider value={{ theme, setTheme, toggleTheme: () => setTheme((current) => current === "dark" ? "light" : "dark"), colorTheme, toggleColorTheme: () => setColorTheme((current) => current === "green" ? "basis-blue" : "green") }}>
      {children}
    </ThemeContext.Provider>
  )
}

export function useTheme() {
  return useContext(ThemeContext)
}
