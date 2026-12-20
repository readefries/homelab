package main

import (
	"math"
	"time"
)

// Sunrise/sunset for a date at a location, via the NOAA solar calculation
// (same algorithm family astral uses: 90.833° sun depression, i.e. 34 arcmin
// refraction plus the solar disc). Accurate to about a minute, which is plenty
// for lights.

// sunEvents returns today's sunrise and sunset at lat/lon (degrees, north/east
// positive), expressed in the location of the given date.
func sunEvents(lat, lon float64, date time.Time) (sunrise, sunset time.Time) {
	y, m, d := date.Date()
	jd := julianDay(y, int(m), d)
	jc := (jd - 2451545) / 36525

	// Geometric mean longitude and mean anomaly of the sun (degrees).
	lsun := math.Mod(280.46646+jc*(36000.76983+0.0003032*jc), 360)
	lsun = norm360(lsun)
	manom := 357.52911 + jc*(35999.05029-0.0001537*jc)
	// Eccentricity of Earth's orbit.
	e := 0.016708634 - jc*(0.000042037+0.0000001267*jc)
	// Equation of the center (degrees).
	sinM := math.Sin(deg2rad(manom))
	c := sinM*(1.914602-jc*(0.004817+0.000014*jc)) +
		math.Sin(deg2rad(2*manom))*(0.019993-0.000101*jc) +
		math.Sin(deg2rad(3*manom))*0.000289
	trueLong := lsun + c
	// Apparent longitude (degrees).
	appLong := trueLong - 0.00569 - 0.00478*math.Sin(deg2rad(125.04-1934.136*jc))
	// Mean and corrected obliquity (degrees).
	eps0 := 23 + (26+(21.448-jc*(46.815+jc*(0.00059-jc*0.001813)))/60)/60
	eps := eps0 + 0.00256*math.Cos(deg2rad(125.04-1934.136*jc))
	// Solar declination (radians).
	decl := math.Asin(math.Sin(deg2rad(eps)) * math.Sin(deg2rad(appLong)))
	// Equation of time (minutes).
	yTan := math.Pow(math.Tan(deg2rad(eps)/2), 2)
	eqTime := 4 * rad2deg(
		yTan*math.Sin(2*deg2rad(lsun))-
			2*e*math.Sin(deg2rad(manom))+
			4*e*yTan*math.Sin(deg2rad(manom))*math.Cos(2*deg2rad(lsun))-
			0.5*yTan*yTan*math.Sin(4*deg2rad(lsun))-
			1.25*e*e*math.Sin(2*deg2rad(manom)))
	// Hour angle of sunrise/sunset (degrees).
	ha := math.Acos(math.Cos(deg2rad(90.833))/(math.Cos(deg2rad(lat))*math.Cos(decl)) -
		math.Tan(deg2rad(lat))*math.Tan(decl))
	haDeg := rad2deg(ha)
	// Sunrise/sunset as minutes past UTC midnight of the date.
	riseMin := 720 - 4*(lon+haDeg) - eqTime
	setMin := 720 - 4*(lon-haDeg) - eqTime
	// riseMin/setMin are minutes past UTC midnight of the date; convert to the
	// date's location so DST is picked up.
	utcMidnight := time.Date(y, m, d, 0, 0, 0, 0, time.UTC)
	return utcMidnight.Add(time.Duration(riseMin) * time.Minute).In(date.Location()),
		utcMidnight.Add(time.Duration(setMin) * time.Minute).In(date.Location())
}

func julianDay(y, m, d int) float64 {
	if m <= 2 {
		y--
		m += 12
	}
	a := y / 100
	b := 2 - a + a/4
	return math.Floor(365.25*float64(y+4716)) + math.Floor(30.6001*float64(m+1)) +
		float64(d+b) - 1524.5
}

func norm360(x float64) float64 {
	for x < 0 {
		x += 360
	}
	for x >= 360 {
		x -= 360
	}
	return x
}

func deg2rad(d float64) float64 { return d * math.Pi / 180 }
func rad2deg(r float64) float64 { return r * 180 / math.Pi }
