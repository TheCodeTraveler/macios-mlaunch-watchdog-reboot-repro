namespace WatchdogRepro;

public static class Program
{
	const string markerPathVariableName = "WATCHDOG_REPRO_MARKER";

	static void Main()
	{
		// xharness uninstalls the app when the run ends, so the marker goes to a host path the simulator shares.
		var markerPath = Environment.GetEnvironmentVariable(markerPathVariableName)
			?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments), "app-started.txt");
		File.WriteAllText(markerPath, DateTimeOffset.UtcNow.ToString("O"));
		Console.WriteLine("WATCHDOG_REPRO_APP_STARTED");
		Environment.Exit(0);
	}
}
