{
  services.journald.settings.Journal = {
    # Log entries can name the address of a visitor.
    MaxRetentionSec = "1month";
    # journald deletes whole files by the age of their first entry. A file covers
    # up to a month by default, so it could expire as soon as it is closed.
    MaxFileSec = "1day";
  };
}
