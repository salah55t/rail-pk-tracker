/// Track status and train direction enums shared across the app.
library;

enum TrackStatus {
  noFix,
  onTrack,
  offTrack,
  estimated,
  lowAccuracy,
  stopped,
}

enum TrainDirection { eastbound, westbound, stopped }

extension TrackStatusX on TrackStatus {
  bool get hasPosition =>
      this == TrackStatus.onTrack ||
      this == TrackStatus.estimated ||
      this == TrackStatus.stopped ||
      this == TrackStatus.offTrack;
}
