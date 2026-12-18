export function CharmLogo({ size = 38 }: { size?: number }) {
  return (
    <span
      className="relative inline-flex items-center justify-center rounded-[12px] shrink-0 select-none overflow-hidden border border-white/18"
      style={{
        width: size,
        height: size,
        background: "linear-gradient(155deg, #171e2f 0%, #090c14 100%)",
        boxShadow: "0 6px 18px rgba(0, 0, 0, 0.5), inset 0 1px 0 rgba(255,255,255,0.28)",
      }}
    >
      <svg
        width={size}
        height={size}
        viewBox="0 0 1024 1024"
        fill="none"
        xmlns="http://www.w3.org/2000/svg"
        aria-hidden="true"
      >
        {/* Minimalist Hardware Puck Body */}
        <rect x="168" y="168" width="688" height="688" rx="194" fill="#fafbfe" />
        {/* Optical Lens Cutout */}
        <circle cx="394" cy="404" r="128" fill="#0b0e16" />
        <circle cx="394" cy="404" r="108" fill="#111624" />
        {/* Bottom Speaker Slot Pill */}
        <rect x="282" y="702" width="460" height="82" rx="41" fill="#0b0e16" />
        {/* Glowing Warm Orange-Red Tally Dot */}
        <circle cx="722" cy="306" r="58" fill="#ff541c" />
      </svg>
    </span>
  );
}
