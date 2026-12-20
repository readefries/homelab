package main

import (
	"testing"
	"time"
)

// Amsterdam (52.13, 5.29), Europe/Amsterdam. Reference values from the NOAA
// calculator / astral; tolerance a few minutes.
func TestSunEventsAmsterdam(t *testing.T) {
	tz, err := time.LoadLocation("Europe/Amsterdam")
	if err != nil {
		t.Fatal(err)
	}
	cases := []struct {
		date                    time.Time
		wantRise, wantSet       time.Time
	}{
		{
			time.Date(2026, 6, 21, 12, 0, 0, 0, tz),
			time.Date(2026, 6, 21, 5, 19, 0, 0, tz),
			time.Date(2026, 6, 21, 22, 4, 0, 0, tz),
		},
		{
			time.Date(2026, 12, 21, 12, 0, 0, 0, tz),
			time.Date(2026, 12, 21, 8, 45, 0, 0, tz),
			time.Date(2026, 12, 21, 16, 30, 0, 0, tz),
		},
	}
	for _, c := range cases {
		rise, set := sunEvents(52.13, 5.29, c.date)
		if d := rise.Sub(c.wantRise); d < -5*time.Minute || d > 5*time.Minute {
			t.Errorf("%s sunrise = %s, want ~%s", c.date.Format("2006-01-02"), rise, c.wantRise)
		}
		if d := set.Sub(c.wantSet); d < -5*time.Minute || d > 5*time.Minute {
			t.Errorf("%s sunset = %s, want ~%s", c.date.Format("2006-01-02"), set, c.wantSet)
		}
	}
}
