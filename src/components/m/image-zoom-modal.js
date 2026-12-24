"use client";

import { useEffect, useRef, useState } from "react";
import { createPortal } from "react-dom";
import { Minus, Plus, RotateCcw, X } from "lucide-react";

const MIN_ZOOM = 0.1;
const MAX_ZOOM = 4;
const STEP = 0.25;

function clampZoom(value) {
  return Math.min(MAX_ZOOM, Math.max(MIN_ZOOM, Math.round(value * 100) / 100));
}

function touchDistance(touches) {
  if (!touches || touches.length < 2) return 0;
  const dx = touches[0].clientX - touches[1].clientX;
  const dy = touches[0].clientY - touches[1].clientY;
  return Math.hypot(dx, dy);
}

export default function ImageZoomModal({ src, alt = "Gambar", onClose }) {
  const [zoom, setZoom] = useState(1);
  const [naturalSize, setNaturalSize] = useState(null);
  const pinchRef = useRef(null);

  useEffect(() => {
    const onKey = (event) => {
      if (event.key === "Escape") onClose();
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [onClose]);

  if (!src || typeof document === "undefined") return null;

  return createPortal(
    <div
      role="dialog"
      aria-modal="true"
      aria-label={alt || "Pratinjau gambar"}
      className="fixed inset-0 z-50 flex flex-col bg-black/90 text-white"
    >
      <header className="flex shrink-0 items-center justify-between gap-2 border-b border-white/15 bg-black/60 px-3 py-2 pt-[max(env(safe-area-inset-top),8px)]">
        <div className="flex items-center gap-1.5">
          <button
            type="button"
            aria-label="Perkecil gambar"
            onClick={() => setZoom((z) => clampZoom(z - STEP))}
            className="grid size-10 place-items-center rounded-xl bg-white/10 hover:bg-white/20"
          >
            <Minus size={18} aria-hidden="true" />
          </button>
          <span className="min-w-12 text-center text-xs font-bold">{Math.round(zoom * 100)}%</span>
          <button
            type="button"
            aria-label="Perbesar gambar"
            onClick={() => setZoom((z) => clampZoom(z + STEP))}
            className="grid size-10 place-items-center rounded-xl bg-white/10 hover:bg-white/20"
          >
            <Plus size={18} aria-hidden="true" />
          </button>
          <button
            type="button"
            aria-label="Reset ukuran gambar"
            onClick={() => setZoom(1)}
            className="grid size-10 place-items-center rounded-xl bg-white/10 hover:bg-white/20"
          >
            <RotateCcw size={16} aria-hidden="true" />
          </button>
        </div>
        <button
          type="button"
          aria-label="Tutup gambar"
          onClick={onClose}
          className="grid size-10 place-items-center rounded-xl bg-white/10 hover:bg-white/20"
        >
          <X size={20} aria-hidden="true" />
        </button>
      </header>

      <div
        className="min-h-0 flex-1 overflow-auto p-4 pb-[max(env(safe-area-inset-bottom),16px)]"
        style={{ touchAction: "pan-x pan-y" }}
        onClick={(event) => {
          if (event.target === event.currentTarget) onClose();
        }}
        onTouchStart={(event) => {
          if (event.touches.length === 2) {
            pinchRef.current = {
              distance: touchDistance(event.touches),
              zoom,
            };
          }
        }}
        onTouchMove={(event) => {
          if (event.touches.length === 2 && pinchRef.current?.distance > 0) {
            const currentDistance = touchDistance(event.touches);
            const scale = currentDistance / pinchRef.current.distance;
            setZoom(clampZoom(pinchRef.current.zoom * scale));
          }
        }}
        onTouchEnd={(event) => {
          if (event.touches.length < 2) pinchRef.current = null;
        }}
      >
        <div className="flex min-h-full min-w-full w-max">
          {/* eslint-disable-next-line @next/next/no-img-element */}
          <img
            src={src}
            alt={alt}
            onLoad={(event) => {
              const { naturalWidth, naturalHeight } = event.currentTarget;
              if (naturalWidth > 0 && naturalHeight > 0) {
                setNaturalSize({ width: naturalWidth, height: naturalHeight });
              }
            }}
            style={
              naturalSize
                ? {
                    width: `${Math.round(naturalSize.width * zoom)}px`,
                    height: `${Math.round(naturalSize.height * zoom)}px`,
                  }
                : undefined
            }
            className="m-auto max-w-none select-none rounded-lg"
          />
        </div>
      </div>
    </div>,
    document.body,
  );
}
