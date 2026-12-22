// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../src/ObscuraAntarcticaDAO.sol";
import "./Mocks.sol";

contract ObscuraAntarcticaDAOProdTest is Test {
    ObscuraAntarcticaDAO dao;
    address constant OBS = 0x57f77AeD5605Be539C055A56fB267D38d794Ec4A;
    address constant PQC = 0x5158443984BC23AAEdcc920Ee39e3f2fEA1E4588;
    address constant ADMIN = 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e;
    address constant DAI = 0xDA10009cBd5D07dd0CeCc66161FC93D7c9000da1;
    address voter1 = address(0xBEEF1);
    address voter2 = address(0xBEEF2);
    address recipient = address(0xCAFE);

    function setUp() public {
        MockERC20 obs = new MockERC20("Obscura", "OBS");
        MockERC20 dai = new MockERC20("DAI", "DAI");
        MockPQCWOTSVerifier pqc = new MockPQCWOTSVerifier();
        vm.etch(OBS, address(obs).code);
        vm.etch(DAI, address(dai).code);
        vm.etch(PQC, address(pqc).code);
        dao = new ObscuraAntarcticaDAO();
    }

    function _mockObsBalance(address who, uint256 bal) internal {
        vm.mockCall(OBS, abi.encodeWithSelector(IERC20.balanceOf.selector, who), abi.encode(bal));
    }
    function _mockTransferFrom(address token, address from, address to, uint256 amount) internal {
        vm.mockCall(token, abi.encodeWithSelector(IERC20.transferFrom.selector, from, to, amount), abi.encode(true));
    }
    function _mockTransfer(address token, address to, uint256 amount) internal {
        vm.mockCall(token, abi.encodeWithSelector(IERC20.transfer.selector, to, amount), abi.encode(true));
    }

    function _mockDaiBalance(address who, uint256 bal) internal {
        vm.mockCall(DAI, abi.encodeWithSelector(IERC20.balanceOf.selector, who), abi.encode(bal));
    }

    function test_NoConstructorArgs_DeploysCleanly() public {
        ObscuraAntarcticaDAO d = new ObscuraAntarcticaDAO();
        assertEq(d.ROBOT_ADMIN(), ADMIN);
        assertEq(d.OBS_TOKEN(), OBS);
    }

    function test_MaxTrancheSizeEnforced() public {
        // max per tranche is 3B/12 = 250M
        uint256 tooMuch = 250_000_000 ether + 1;
        uint256 projectId = dao.PROJECT_WARM_OCEAN_WATER();
        vm.prank(voter1);
        vm.expectRevert(ObscuraAntarcticaDAO.TrancheAmountTooLarge.selector);
        dao.createProposal(projectId, tooMuch, recipient, "too big");
    }

    function test_QuorumRequired() public {
        bytes memory pk = bytes("PK");
        vm.prank(ADMIN);
        dao.setupRoomieRobotAndLock(pk, bytes32("R"), keccak256("a"));
        uint256 target = dao.BONDING_CURVE_TARGET_DAI();
        _mockTransferFrom(DAI, voter2, address(dao), target);
        vm.prank(voter2);
        dao.contributeDAI(target);
        _mockObsBalance(address(dao), 1_000_000e18);

        // create proposal (costs 50 LP) but no votes
        vm.prank(voter1);
        uint256 id = dao.createProposal(dao.PROJECT_WARM_OCEAN_WATER(), 100e18, recipient, "x");
        vm.warp(block.timestamp + 8 days);
        assertFalse(dao.proposalPassed(id)); // quorum not met

        bytes32 d = dao.getRobotAuthDigest(id);
        bytes memory sig = abi.encodePacked(d, pk);
        vm.mockCall(PQC, abi.encodeWithSignature("verify(bytes32,bytes,bytes)", d, sig, pk), abi.encode(true));
        vm.expectRevert(ObscuraAntarcticaDAO.ProposalNotPassed.selector);
        dao.executeProposalWithRobotAuth(id, sig);
    }

    function test_VoteWeightIsOneToOne() public {
        vm.prank(voter1);
        uint256 id = dao.createProposal(dao.PROJECT_WARM_OCEAN_WATER(), 100e18, recipient, "x");
        vm.prank(voter1);
        dao.vote(id, true, 10); // uses 10 LP (total 60 used including proposal)
        ObscuraAntarcticaDAO.Proposal memory p = dao.getProposal(id);
        assertEq(p.forVotes, 10);
        assertEq(p.againstVotes, 0);
    }

    function test_CannotVoteTwice() public {
        vm.prank(voter1);
        uint256 id = dao.createProposal(dao.PROJECT_WARM_OCEAN_WATER(), 100e18, recipient, "x");
        vm.prank(voter1);
        dao.vote(id, true, 10);
        vm.prank(voter1);
        vm.expectRevert(ObscuraAntarcticaDAO.AlreadyVoted.selector);
        dao.vote(id, true, 10);
    }

    function test_MonthlyEpochReset() public {
        uint256 projectId = dao.PROJECT_WARM_OCEAN_WATER();
        vm.prank(voter1);
        dao.createProposal(projectId, 100e18, recipient, "x");
        assertEq(dao.lpRemaining(voter1), 50);
        vm.warp(block.timestamp + 31 days);
        assertEq(dao.lpRemaining(voter1), 100);
    }

    function test_RescueForeignTokenWorksBeforeRevoke() public {
        MockERC20 junk = new MockERC20("JUNK", "JNK");
        junk.mint(address(dao), 500);
        vm.startPrank(ADMIN);
        dao.setupRoomieRobotAndLock(hex"01", bytes32("R"), keccak256("a"));
        dao.rescueForeignToken(address(junk), ADMIN, 500);
        vm.stopPrank();
        assertEq(junk.balanceOf(ADMIN), 500);
    }

    function test_RescueBlockedAfterRevoke() public {
        MockERC20 junk = new MockERC20("JUNK", "JNK");
        junk.mint(address(dao), 500);
        vm.startPrank(ADMIN);
        dao.setupRoomieRobotAndLock(hex"01", bytes32("R"), keccak256("a"));
        dao.revokeUpdatePermission();
        vm.expectRevert(ObscuraAntarcticaDAO.UpdatesRevoked.selector);
        dao.rescueForeignToken(address(junk), ADMIN, 500);
        vm.stopPrank();
    }

    function test_DirectDaiDoesNotAutoCountUntilSyncOrContribute() public {
        // totalDaiRaised tracks contributions; sync picks up balance
        _mockDaiBalance(address(dao), 5_000_000_000e18);
        assertFalse(dao.bondingCurveUnlocked());
        dao.syncBondingCurveUnlock();
        assertTrue(dao.bondingCurveUnlocked());
    }

    function test_ProjectIdsAndRules() public view {
        uint256[3] memory ids = dao.projectIds();
        assertEq(ids[0], dao.PROJECT_WARM_OCEAN_WATER());
        assertEq(ids[1], dao.PROJECT_ICE_GLACIER_NUCLEAR_DEFENSE());
        assertEq(ids[2], dao.PROJECT_CLOUD_QUANTUM_SIMS());
        (bool configured, bool updatable, address admin) = dao.isReadyForImmutableLock();
        assertFalse(configured);
        assertTrue(updatable);
        assertEq(admin, ADMIN);
    }

    function test_VerifierFallback_StatusCodeSelector_524575e3() public {
        // Simulate a verifier that only implements selector 0x524575e3 (status-code style).
        vm.etch(PQC, hex"");

        bytes memory pk = bytes("PK");
        vm.prank(ADMIN);
        dao.setupRoomieRobotAndLock(pk, bytes32("R"), keccak256("a"));
        uint256 target = dao.BONDING_CURVE_TARGET_DAI();
        _mockTransferFrom(DAI, voter2, address(dao), target);
        vm.prank(voter2);
        dao.contributeDAI(target);
        _mockObsBalance(address(dao), 1_000_000e18);

        // create + pass proposal
        uint256 projectId = dao.PROJECT_WARM_OCEAN_WATER();
        vm.prank(voter1);
        uint256 id = dao.createProposal(projectId, 100e18, recipient, "x");
        vm.prank(voter1);
        dao.vote(id, true, 50);
        vm.prank(voter2);
        dao.vote(id, true, 50);
        vm.warp(block.timestamp + 8 days);

        bytes32 digest = dao.getRobotAuthDigest(id);
        bytes memory sig = bytes("sig");
        // Mock the raw selector 0x524575e3 (bytes,bytes32,bytes) => returns 0 (OK status code)
        bytes memory callData = abi.encodeWithSelector(bytes4(0x524575e3), sig, digest, pk);
        vm.mockCall(PQC, callData, abi.encode(uint256(0)));
        _mockTransfer(OBS, recipient, 100e18);

        dao.executeProposalWithRobotAuth(id, sig);
        assertTrue(dao.getProposal(id).executed);
    }

    function test_VerifierFallback_StatusCodeNonZeroRejected() public {
        vm.etch(PQC, hex"");

        bytes memory pk = bytes("PK");
        vm.prank(ADMIN);
        dao.setupRoomieRobotAndLock(pk, bytes32("R"), keccak256("a"));
        uint256 target = dao.BONDING_CURVE_TARGET_DAI();
        _mockTransferFrom(DAI, voter2, address(dao), target);
        vm.prank(voter2);
        dao.contributeDAI(target);
        _mockObsBalance(address(dao), 1_000_000e18);

        uint256 projectId = dao.PROJECT_WARM_OCEAN_WATER();
        vm.prank(voter1);
        uint256 id = dao.createProposal(projectId, 100e18, recipient, "x");
        vm.prank(voter1);
        dao.vote(id, true, 50);
        vm.prank(voter2);
        dao.vote(id, true, 50);
        vm.warp(block.timestamp + 8 days);

        bytes32 digest = dao.getRobotAuthDigest(id);
        bytes memory sig = bytes("sig");
        // verifier returns 2 (ERR_MERKLE / non-OK) for both arg orders
        vm.mockCall(PQC, abi.encodeWithSelector(bytes4(0x524575e3), sig, digest, pk), abi.encode(uint256(2)));
        vm.mockCall(PQC, abi.encodeWithSelector(bytes4(0x524575e3), pk, digest, sig), abi.encode(uint256(2)));

        vm.expectRevert(ObscuraAntarcticaDAO.InvalidRobotSignature.selector);
        dao.executeProposalWithRobotAuth(id, sig);
    }
}
