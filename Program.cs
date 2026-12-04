namespace WatchdogRepro;

public static class Program
{
	public const string StartedMarkerFileName = "app-started.txt";

	static void Main()
	{
		// A file proves the app ran even if the harness loses its console output.
		var markerPath = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments), StartedMarkerFileName);
		File.WriteAllText(markerPath, DateTimeOffset.UtcNow.ToString("O"));
		Console.WriteLine("WATCHDOG_REPRO_APP_STARTED");
		Environment.Exit(0);
	}
}
