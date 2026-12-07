package main

import (
	"math"
)

// penSpeed is how far the simulated pen moves per sample, in scene units.
const penSpeed = 4.0

// sample is one pen sample in scene coordinates with its pressure.
type sample struct {
	X, Y, P float64
}

// pressureAt varies pressure smoothly between 0.3 and 0.9.
func pressureAt(i int) float64 {
	return 0.6 + 0.3*math.Sin(float64(i)/9)
}

func round2(v float64) float64 {
	return math.Round(v*100) / 100
}

// curve turns f(t), t from 0 to 1, into evenly timed pen samples.
func curve(length float64, f func(t float64) (x, y float64)) []sample {
	n := max(int(length/penSpeed), 2)
	out := make([]sample, 0, n+1)
	for i := 0; i <= n; i++ {
		x, y := f(float64(i) / float64(n))
		out = append(out, sample{round2(x), round2(y), round2(pressureAt(i))})
	}
	return out
}

// polyline samples a path through the given corners at pen speed.
func polyline(corners ...[2]float64) []sample {
	out := []sample{{corners[0][0], corners[0][1], round2(pressureAt(0))}}
	for k := 1; k < len(corners); k++ {
		a, b := corners[k-1], corners[k]
		steps := max(int(math.Hypot(b[0]-a[0], b[1]-a[1])/penSpeed), 1)
		for s := 1; s <= steps; s++ {
			t := float64(s) / float64(steps)
			out = append(out, sample{
				round2(a[0] + (b[0]-a[0])*t), round2(a[1] + (b[1]-a[1])*t), round2(pressureAt(len(out))),
			})
		}
	}
	return out
}

func sineWave(x, y, w float64) []sample {
	return curve(w*1.3, func(t float64) (float64, float64) {
		return x + w*t, y + 30*math.Sin(t*4*math.Pi)
	})
}

func loops(x, y, w float64) []sample {
	return curve(w*3, func(t float64) (float64, float64) {
		a := t * 5 * 2 * math.Pi
		return x + w*t + 25*math.Cos(a+math.Pi), y + 25*math.Sin(a)
	})
}

func spiral(cx, cy, r float64) []sample {
	return curve(r*14, func(t float64) (float64, float64) {
		a := t * 3 * 2 * math.Pi
		return cx + r*t*math.Cos(a), cy + r*t*math.Sin(a)
	})
}

func oval(cx, cy, rx, ry float64) []sample {
	return curve(2*math.Pi*max(rx, ry), func(t float64) (float64, float64) {
		a := -math.Pi/2 + t*2*math.Pi
		return cx + rx*math.Cos(a), cy + ry*math.Sin(a)
	})
}

// word returns the strokes that write "KOBO" with its top left at x, y,
// letters 60 units tall.
func word(x, y float64) [][]sample {
	h := 60.0
	return [][]sample{
		polyline([2]float64{x, y}, [2]float64{x, y + h}),
		polyline([2]float64{x + 35, y}, [2]float64{x + 2, y + h/2}, [2]float64{x + 38, y + h}),
		oval(x+75, y+h/2, 22, h/2),
		polyline([2]float64{x + 115, y}, [2]float64{x + 115, y + h}),
		polyline([2]float64{x + 115, y}, [2]float64{x + 140, y + 4}, [2]float64{x + 145, y + 14},
			[2]float64{x + 140, y + 26}, [2]float64{x + 115, y + h/2}, [2]float64{x + 145, y + 36},
			[2]float64{x + 150, y + 48}, [2]float64{x + 142, y + 58}, [2]float64{x + 115, y + h}),
		oval(x+185, y+h/2, 22, h/2),
	}
}

// penStroke is a stroke to draw: its pen settings and samples.
type penStroke struct {
	color   string
	width   float64
	samples []sample
}

// page returns the synthetic handwriting with its top at top.
func page(top float64) []penStroke {
	var out []penStroke
	for _, s := range word(60, top) {
		out = append(out, penStroke{"#1e1e1e", 2, s})
	}
	return append(out,
		penStroke{"#1971c2", 2, sineWave(320, top+30, 320)},
		penStroke{"#e03131", 1, loops(60, top+150, 400)},
		penStroke{"#2f9e44", 2, spiral(580, top+170, 70)},
		penStroke{"#868e96", 1, sineWave(60, top+240, 500)},
		penStroke{"#1e1e1e", 4, []sample{{560, top + 60, 0.7}}},
	)
}
