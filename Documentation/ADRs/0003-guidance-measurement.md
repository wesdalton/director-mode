# ADR-0003: Guidance measurement simplifications

**Status:** accepted · **Spec:** §14.1–14.2, ACC-64

- **Subject tracking:** `VNDetectHumanBodyPoseRequest` at ≤10 Hz on video frames. The anchor is the shoulder
  midpoint and apparent size is shoulder width (not whole-body height). The first device test showed that the hip
  joints Vision reports are too weak to rely on: 0.30–0.37 confidence on a clear full-length photo, and 0 once the
  person fills the frame. Shoulders measure 0.4–0.8. Joints count at confidence ≥ 0.2. Frame orientation comes from
  the buffer's shape. Turning the body sideways shrinks shoulder width; calibrate on devices. The person nearest the last tracked anchor
  is selected; two candidates within 1.3× distance make the reading ambiguous ("Hold steady").
- **Scale observability:** "positive evidence" means shoulder confidence ≥ 0.3 and < 10 % relative spread of shoulder width
  over the last 5 samples. The background feature-registration estimator from §14.1 is **not implemented**, so a
  confident person in front of a blank sky can still turn Distance green (ACC-64 not met).
- **Roll:** `atan2(g.x, −g.y)` from CoreMotion gravity, unobservable below 0.25 g in the screen plane.
- **Thresholds/dwell:** exactly §14.4 (3 %/5 %, 2 %/3.5 %, 1°/1.75°, 500 ms dwell, 200 ms measurement freshness, 100 ms
  motion skew, 500 ms Subject freshness). They are encoded in `GuidancePolicy` and unit-tested, but not yet calibrated on
  devices.
- **Reference:** Vision on the downsampled still (largest person) on the Photographer. The Subject runs the same detector
  on the review image for Auto-frame and person selection.

Upgrade path: add `VNHomographicImageRegistrationRequest`-based background consistency to `handlePose` and require it in
`scaleObservable`.
