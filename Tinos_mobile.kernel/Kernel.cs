using System;
using Tinos_mobile.UI;
using Sys = Cosmos.Kernel.System;
using Utils = Tinos_mobile.Utilities;

namespace Tinos_mobile.kernel
{
    /// <summary>
    /// Main kernel class - inherits from Cosmos.Kernel.System.Kernel.
    /// </summary>
    public class Kernel : Sys.Kernel
    {
        protected override void BeforeRun()
        {
            MainInterface mainInterface = new MainInterface();
            mainInterface.Initialize();
        }

        protected override void Run()
        {
            MainInterface mainInterface = new MainInterface();
            while (true)
            {
                mainInterface.main();

            }
        }
    }
}
