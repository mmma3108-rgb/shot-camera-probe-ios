# Stable baseline: SHOT 0.4.0

This is the reference version accepted after user device testing on 2026-12-23.

- App version / build: **0.4.0 / 4**
- Executable source commit: `94ac7f0075fecb16e0711d8e5d2bee87989b2818`
- Validated build: <https://github.com/mmma3108-rgb/shot-camera-probe-ios/actions/runs/51222659792>
- Installer release: <https://github.com/mmma3108-rgb/shot-camera-probe-ios/releases/tag/v0.4.0>
- Installer SHA-256: `ef1cb4889db9a952cf6eebac7553f378f95f2827bb210263d3365460da429bf6`
- Reference branch: `baseline/v0.4.0`
- Reference tag: `baseline-v0.4.0-20261223`

The baseline includes manual origin adjustment and magnification, native motion-streak tracking, direction/distance continuity checks, conservative loss handling, full source-frame indexing and quarter-speed playback. It does not generate predicted trail coordinates.

Keep the reference tag and branch at this version. Prediction/reacquisition work belongs on `feature/prediction-reacquisition`, with a new app/report version. Keep observed and predicted positions distinct in stored data even if their display colors are unified later. Preserve `.analysis-v040.json` results.

Validation for the next version must compare existing visible tracking against this baseline, then test short hidden intervals, reappearance consistency and uncertainty-based termination. Screen overlap with a scene object is not evidence of physical collision. Evaluate inferred points against independently visible ball positions, and keep inference-only positions out of reference labels.

Restore source from the reference tag into a separate checkout. Restore the installer from the release or the local backup and sign it again through AltServer using the existing Apple account. The unsigned IPA can be retained; development signatures still require renewal. Device-only videos and analysis files require a separate export/backup.
