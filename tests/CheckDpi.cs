using System;
using System.Diagnostics;
using System.Runtime.InteropServices;

internal static class CheckDpi
{
    [DllImport("shcore.dll")]
    private static extern int GetProcessDpiAwareness(IntPtr processHandle, out int awareness);

    private static int Main(string[] args)
    {
        if (args.Length != 1) return 2;
        int processId;
        if (!int.TryParse(args[0], out processId)) return 2;
        using (Process process = Process.GetProcessById(processId))
        {
            int awareness;
            int result = GetProcessDpiAwareness(process.Handle, out awareness);
            Console.WriteLine("Result={0};Awareness={1}", result, awareness);
            return result == 0 && awareness == 2 ? 0 : 1;
        }
    }
}
