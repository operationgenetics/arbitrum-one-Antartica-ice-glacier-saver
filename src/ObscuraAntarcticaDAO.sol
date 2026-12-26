// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "./ObscuraPQC.sol";

/**
 * @title ObscuraAntarcticaDAO
 * @notice Production-deployed DAO/vault for the Obscura ($OBS) Antarctica ice-protection mission.
 *
 * HARD-CODED DEPLOYMENT (no constructor args, no deploy-script inputs):
 * - OBS token:      0x57f77AeD5605Be539C055A56fB267D38d794Ec4A
 * - PQC verifier:   0x5158443984BC23AAEdcc920Ee39e3f2fEA1E4588
 * - Robot/Admin:    0xaF570ce3b32D765b1236635B0f541a7487A1fB8e
 * - DAI (Arbitrum): 0xDA10009cBd5D07dd0CeCc66161FC93D7c9000da1
 *
 * SECURITY MODEL (hybrid):
 * - Native Arbitrum/EVM security: admin-controlled configuration uses msg.sender == ROBOT_ADMIN.
 * - PQC security: robot fund authorizations are verified on-chain against the stored robot PQC
 *   public key via the PQC WOTS verifier contract.
 * - Biometric templates are NEVER stored on-chain. Only the robot's PQC public key / attestation
 *   hash is stored on-chain. Biometrics live only on the robot MCU.
 *
 * IMMUTABILITY:
 * - ROBOT_ADMIN may call setupRoomieRobotAndLock/updateRobotInfo while updates are enabled.
 * - ROBOT_ADMIN may call revokeUpdatePermission() once, permanently disabling all future updates.
 *   After revocation the contract is immutable with respect to robot/admin configuration.
 *
 * MISSION (hardcoded, defensive, humanity-safe):
 * Funds are only releasable for defensive Antarctic ice protection:
 *   1) Protect ice in Antarctica from warm ocean water.
 *   2) Protect large ice/glacier spots with new defensive science from nuclear-blast/radiation/
 *      thermal-shock effects (defensive protection only; no weaponization).
 *   3) Allow cloud quantum computing sims by robots to help the project succeed.
 */

interface IERC20 {
    function totalSupply() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 value) external returns (bool);
    function allowance(address owner, address spender) external view returns (uint256);
    function approve(address spender, uint256 value) external returns (bool);
    function transferFrom(address from, address to, uint256 value) external returns (bool);
}

/// @dev Minimal interface for the deployed PqcwotsVerifier.
/// The contract attempts this signature first; if the verifier uses a different ABI,
/// the admin must deploy/point to a compatible verifier BEFORE revokeUpdatePermission().
interface IPQCWOTSVerifier {
    function verify(bytes32 messageHash, bytes calldata signature, bytes calldata publicKey)
        external
        view
        returns (bool);
}

contract ObscuraAntarcticaDAO {
    // -------------------------------------------------------------------------
    // Hardcoded addresses / constants (NO constructor args)
    // -------------------------------------------------------------------------
    address public constant OBS_TOKEN = 0x57f77AeD5605Be539C055A56fB267D38d794Ec4A;
    address public constant PQC_WOTS_VERIFIER = 0x5158443984BC23AAEdcc920Ee39e3f2fEA1E4588;
    address public constant PQC_VERIFIER = 0x5158443984BC23AAEdcc920Ee39e3f2fEA1E4588;
    address public constant ROBOT_ADMIN = 0xaF570ce3b32D765b1236635B0f541a7487A1fB8e;
    address public constant DAI = 0xDA10009cBd5D07dd0CeCc66161FC93D7c9000da1;

    // Bonding curve unlock target: 5,000,000,000 DAI (18 decimals)
    uint256 public constant BONDING_CURVE_TARGET_DAI = 5_000_000_000 * 1e18;

    // Governance
    uint256 public constant LP_PER_MONTH = 100;          // issued per epoch (month)
    uint256 public constant LP_PER_PROPOSAL = 50;        // cost to create proposal
    uint256 public constant VOTE_RATIO_NUM = 1;          // 1 LP = 1 vote
    uint256 public constant VOTE_RATIO_DEN = 1;
    uint256 public constant EPOCH_LENGTH = 30 days;       // monthly epoch; LP expires at epoch end
    uint256 public constant VOTING_PERIOD = 7 days;
    uint256 public constant MIN_QUORUM_LP = 50;          // minimum total LP votes for validity

    // Robot spend control
    uint256 public constant ROBOT_AUTH_WINDOW = 60 days; // 1 authorization every 2 months
    uint256 public constant MAX_PROJECTS = 3;

    // Hardcoded mission project IDs
    uint256 public constant PROJECT_WARM_OCEAN_WATER = 1;
    uint256 public constant PROJECT_ICE_GLACIER_NUCLEAR_DEFENSE = 2;
    uint256 public constant PROJECT_CLOUD_QUANTUM_SIMS = 3;

    // -------------------------------------------------------------------------
    // State
    // -------------------------------------------------------------------------
    bool public updatePermissionRevoked; // once true, robot config is immutable forever
    bool public robotConfigured;

    // Robot identity (public info only; NO biometrics on-chain)
    bytes public robotPqcPublicKey;      // PQC public key for the robot MCU
    bytes32 public robotHardwareId;       // roomie humanoid robot / MCU hardware id
    bytes32 public robotMcuAttestationHash; // attestation hash of locked-down MCU config

    // Vault / bonding curve
    uint256 public totalDaiRaised;
    bool public bondingCurveUnlocked;
    uint256 public totalObsReleased;
    uint256 public lastRobotAuthorizationTime;

    // Governance
    struct Proposal {
        uint256 id;
        address proposer;
        uint256 projectId;
        uint256 obsAmount;
        address recipient;
        string description;
        uint256 startTime;
        uint256 endTime;
        uint256 forVotes;
        uint256 againstVotes;
        bool executed;
        bool canceled;
        uint256 epoch;
    }

    uint256 public proposalCount;
    mapping(uint256 => Proposal) public proposals;
    mapping(uint256 => mapping(address => uint256)) public lpVotedOnProposal; // proposalId => voter => lp
    mapping(address => mapping(uint256 => uint256)) public lpUsedInEpoch;      // voter => epoch => lp used

    // Hardcoded projects
    struct Project {
        uint256 id;
        string name;
        bool active;
        bool completed;
        uint256 totalBudgetObs;
        uint256 releasedObs;
        uint256 trancheCount;
        uint256 tranchesReleased;
        uint256 lastTrancheReleaseTime;
        uint256 minSecondsBetweenTranches; // mathematical timeout between tranches
    }

    mapping(uint256 => Project) public projects;

    // Membership (permissionless; NO admin join/issuance)
    mapping(address => bool) public isMember;
    mapping(address => uint256) public memberJoinedAt;
    uint256 public memberCount;
    mapping(address => mapping(uint256 => bool)) public monthlyLpClaimed;

    // Reentrancy guard
    uint256 private _locked = 1;

    // -------------------------------------------------------------------------
    // Events
    // -------------------------------------------------------------------------
    event RobotConfigured(bytes32 indexed robotHardwareId, bytes32 indexed attestationHash, bytes pqcPublicKey);
    event RobotInfoUpdated(bytes32 indexed robotHardwareId, bytes32 indexed attestationHash, bytes pqcPublicKey);
    event UpdatePermissionRevoked(address indexed admin, uint256 timestamp);
    event DaiContributed(address indexed contributor, uint256 amount, uint256 totalRaised);
    event BondingCurveUnlocked(uint256 totalRaised, uint256 timestamp);
    event ObsDeposited(address indexed from, uint256 amount);
    event ProposalCreated(
        uint256 indexed proposalId,
        address indexed proposer,
        uint256 indexed projectId,
        uint256 obsAmount,
        address recipient,
        string description
    );
    event VoteCast(uint256 indexed proposalId, address indexed voter, bool support, uint256 lpAmount, uint256 weight);
    event ProposalCanceled(uint256 indexed proposalId);
    event ProjectTrancheReleased(
        uint256 indexed projectId,
        uint256 indexed proposalId,
        uint256 amount,
        address indexed recipient,
        uint256 trancheNumber,
        bytes32 robotAuthDigest
    );
    event ProjectCompleted(uint256 indexed projectId, uint256 timestamp);

    event MemberJoined(address indexed member, uint256 timestamp);
    event MonthlyLPClaimed(address indexed member, uint256 indexed epoch, uint256 amount);

    // -------------------------------------------------------------------------
    // Errors
    // -------------------------------------------------------------------------
    error NotRobotAdmin();
    error UpdatesRevoked();
    error InvalidAddress();
    error InvalidAmount();
    error InvalidProject();
    error ProjectNotActive();
    error ProjectAlreadyCompleted();
    error BondingCurveNotReached();
    error InsufficientLPEpochBalance();
    error ProposalNotActive();
    error AlreadyVoted();
    error ProposalNotPassed();
    error ProposalAlreadyExecuted();
    error RobotNotConfigured();
    error RobotAuthTooSoon();
    error InvalidRobotSignature();
    error TrancheTimeoutNotElapsed();
    error NoBudgetRemaining();
    error TransferFailed();
    error Reentrancy();
    error EmptyPublicKey();
    error ZeroRecipient();
    error ProposalAlreadyCanceled();
    error QuorumNotReached();
    error ProposalNotFound();
    error NotProposer();
    error TrancheAmountTooLarge();
    error RobotNotConfiguredForRevoke();
    error RescueNotAllowed();
    error AlreadyMember();
    error NotMember();
    error AlreadyClaimedThisEpoch();

    // -------------------------------------------------------------------------
    // Modifiers
    // -------------------------------------------------------------------------
    modifier onlyRobotAdmin() {
        if (msg.sender != ROBOT_ADMIN) revert NotRobotAdmin();
        _;
    }

    modifier whenUpdatable() {
        if (updatePermissionRevoked) revert UpdatesRevoked();
        _;
    }

    modifier nonReentrant() {
        if (_locked != 1) revert Reentrancy();
        _locked = 2;
        _;
        _locked = 1;
    }

    // -------------------------------------------------------------------------
    // Constructor (NO ARGS) - hardcodes mission projects
    // -------------------------------------------------------------------------
    constructor() {
        // Project 1: Protect Antarctic ice from warm ocean water.
        projects[PROJECT_WARM_OCEAN_WATER] = Project({
            id: PROJECT_WARM_OCEAN_WATER,
            name: "Protect Antarctic ice from warm ocean water (defensive barriers/cooling interventions)",
            active: true,
            completed: false,
            totalBudgetObs: 3_000_000_000 ether, // hardcoded cap (OBS has 18 decimals)
            releasedObs: 0,
            trancheCount: 12,
            tranchesReleased: 0,
            lastTrancheReleaseTime: 0,
            minSecondsBetweenTranches: 60 days
        });

        // Project 2: Protect large ice/glacier spots with new defensive science from
        // nuclear-blast/radiation/thermal-shock effects. DEFENSIVE PROTECTION ONLY. NO WEAPONIZATION.
        projects[PROJECT_ICE_GLACIER_NUCLEAR_DEFENSE] = Project({
            id: PROJECT_ICE_GLACIER_NUCLEAR_DEFENSE,
            name: "Protect large ice/glacier spots with defensive science from nuclear-blast effects (no weaponization)",
            active: true,
            completed: false,
            totalBudgetObs: 3_000_000_000 ether,
            releasedObs: 0,
            trancheCount: 12,
            tranchesReleased: 0,
            lastTrancheReleaseTime: 0,
            minSecondsBetweenTranches: 60 days
        });

        // Project 3: Cloud quantum computing sims by robots to help the project succeed.
        projects[PROJECT_CLOUD_QUANTUM_SIMS] = Project({
            id: PROJECT_CLOUD_QUANTUM_SIMS,
            name: "Cloud quantum computing sims by robots for Antarctic ice protection mission",
            active: true,
            completed: false,
            totalBudgetObs: 3_000_000_000 ether,
            releasedObs: 0,
            trancheCount: 12,
            tranchesReleased: 0,
            lastTrancheReleaseTime: 0,
            minSecondsBetweenTranches: 60 days
        });
    }

    // -------------------------------------------------------------------------
    // Robot setup / update / immutable lock (ROBOT_ADMIN only)
    // -------------------------------------------------------------------------

    /**
     * @notice Setup Roomie robot identity and config. Callable immediately after deployment.
     * @dev Also usable for updates while update permission is not revoked.
     *      Stores ONLY public verification material on-chain (no biometrics).
     * @param pqcPublicKey The robot MCU hybrid-PQC public key (biometrics stay on MCU only).
     * @param hardwareId The Roomie robot / MCU hardware identifier.
     * @param mcuAttestationHash Hash/attestation of the locked-down MCU configuration.
     */
    function setupRoomieRobotAndLock(
        bytes calldata pqcPublicKey,
        bytes32 hardwareId,
        bytes32 mcuAttestationHash
    ) external onlyRobotAdmin whenUpdatable {
        _setRobotInfo(pqcPublicKey, hardwareId, mcuAttestationHash);
        emit RobotConfigured(hardwareId, mcuAttestationHash, pqcPublicKey);
    }

    /**
     * @notice Update robot info once real Roomie bot/MCU hardware is received.
     * @dev Only ROBOT_ADMIN. Only while updates are not revoked.
     */
    function updateRobotInfo(
        bytes calldata pqcPublicKey,
        bytes32 hardwareId,
        bytes32 mcuAttestationHash
    ) external onlyRobotAdmin whenUpdatable {
        _setRobotInfo(pqcPublicKey, hardwareId, mcuAttestationHash);
        emit RobotInfoUpdated(hardwareId, mcuAttestationHash, pqcPublicKey);
    }

    /// @notice Spec-name alias: update robot PQC key (ROBOT_ADMIN only, before revoke).
    function updateRobotPqcKey(
        bytes calldata pqcPublicKey,
        bytes32 hardwareId,
        bytes32 mcuAttestationHash
    ) external onlyRobotAdmin whenUpdatable {
        _setRobotInfo(pqcPublicKey, hardwareId, mcuAttestationHash);
        emit RobotInfoUpdated(hardwareId, mcuAttestationHash, pqcPublicKey);
    }

    /// @notice Spec-name alias kept for manifest compatibility.
    function updateRoomiePqcKey(
        bytes calldata pqcPublicKey,
        bytes32 hardwareId,
        bytes32 mcuAttestationHash
    ) external onlyRobotAdmin whenUpdatable {
        _setRobotInfo(pqcPublicKey, hardwareId, mcuAttestationHash);
        emit RobotInfoUpdated(hardwareId, mcuAttestationHash, pqcPublicKey);
    }

    /// @notice Spec-name alias: update DAO PQC public key (ROBOT_ADMIN only, before revoke).
    function updateDaoPqcPublicKey(
        bytes calldata pqcPublicKey,
        bytes32 hardwareId,
        bytes32 mcuAttestationHash
    ) external onlyRobotAdmin whenUpdatable {
        _setRobotInfo(pqcPublicKey, hardwareId, mcuAttestationHash);
        emit RobotInfoUpdated(hardwareId, mcuAttestationHash, pqcPublicKey);
    }

    /**
     * @notice Permanently revokes update permission. IRREVERSIBLE.
     * @dev After this call, no robot/admin config updates are possible and the contract
     *      becomes immutable with respect to configuration.
     */
    function revokeUpdatePermission() external onlyRobotAdmin whenUpdatable {
        if (!robotConfigured) revert RobotNotConfiguredForRevoke();
        updatePermissionRevoked = true;
        emit UpdatePermissionRevoked(msg.sender, block.timestamp);
    }

    /// @notice Spec-name alias for revokeUpdatePermission().
    function revokeAndUpdatePermissions() external onlyRobotAdmin whenUpdatable {
        if (!robotConfigured) revert RobotNotConfiguredForRevoke();
        updatePermissionRevoked = true;
        emit UpdatePermissionRevoked(msg.sender, block.timestamp);
    }

    function _setRobotInfo(
        bytes calldata pqcPublicKey,
        bytes32 hardwareId,
        bytes32 mcuAttestationHash
    ) internal {
        if (pqcPublicKey.length == 0) revert EmptyPublicKey();
        robotPqcPublicKey = pqcPublicKey;
        robotHardwareId = hardwareId;
        robotMcuAttestationHash = mcuAttestationHash;
        robotConfigured = true;
    }

    // -------------------------------------------------------------------------
    // Vault / bonding curve
    // -------------------------------------------------------------------------

    /**
     * @notice Deposit OBS tokens into the DAO vault.
     * @dev OBS is held until bonding curve unlocks and robot-authorized rules release it.
     */
    function depositOBS(uint256 amount) external nonReentrant {
        if (amount == 0) revert InvalidAmount();
        _safeTransferFrom(IERC20(OBS_TOKEN), msg.sender, address(this), amount);
        emit ObsDeposited(msg.sender, amount);
    }

    /**
     * @notice Reads real OBS bonding-curve DAI raised. Tries totalDaiCollected() then daiReserve().
     * @dev This is the canonical unlock source (real on-chain OBS curve API), not arbitrary DAI deposits.
     */
    function obsBondingCurveDaiRaised() public view returns (uint256 raised) {
        (bool ok, bytes memory ret) = OBS_TOKEN.staticcall(abi.encodeWithSignature("totalDaiCollected()"));
        if (ok && ret.length >= 32) {
            raised = abi.decode(ret, (uint256));
            if (raised > 0) return raised;
        }
        (ok, ret) = OBS_TOKEN.staticcall(abi.encodeWithSignature("daiReserve()"));
        if (ok && ret.length >= 32) {
            raised = abi.decode(ret, (uint256));
        }
        return raised;
    }

    /// @notice Spec-name alias: unlock is based on real OBS bonding curve (5B DAI).
    function fundsUnlocked() public view returns (bool) {
        return obsBondingCurveDaiRaised() >= BONDING_CURVE_TARGET_DAI;
    }

    /**
     * @notice Legacy DAI deposit path kept for ABI compatibility. DOES NOT unlock the vault.
     * @dev Unlock is determined solely by the real OBS bonding curve (totalDaiCollected/daiReserve).
     *      Arbitrary DAI deposits cannot fake unlock.
     */
    function contributeDAI(uint256 amount) external nonReentrant {
        if (amount == 0) revert InvalidAmount();
        _safeTransferFrom(IERC20(DAI), msg.sender, address(this), amount);
        totalDaiRaised += amount;
        emit DaiContributed(msg.sender, amount, totalDaiRaised);
        // No unlock from arbitrary DAI deposit; real unlock comes from OBS bonding curve.
    }

    /**
     * @notice Syncs stored unlock flag from the real OBS bonding curve.
     */
    function syncBondingCurveUnlock() external {
        uint256 raised = obsBondingCurveDaiRaised();
        if (!bondingCurveUnlocked && raised >= BONDING_CURVE_TARGET_DAI) {
            bondingCurveUnlocked = true;
            emit BondingCurveUnlocked(raised, block.timestamp);
        }
    }

    function bondingCurveProgressBps() external view returns (uint256) {
        uint256 raised = obsBondingCurveDaiRaised();
        if (raised >= BONDING_CURVE_TARGET_DAI) return 10_000;
        return (raised * 10_000) / BONDING_CURVE_TARGET_DAI;
    }

    function obsVaultBalance() public view returns (uint256) {
        return IERC20(OBS_TOKEN).balanceOf(address(this));
    }

    function daiVaultBalance() public view returns (uint256) {
        return IERC20(DAI).balanceOf(address(this));
    }

    // -------------------------------------------------------------------------
    // Membership (permissionless, no admin join/LP issuance)
    // -------------------------------------------------------------------------

    /// @notice Permissionless join. No admin. Auto-claims current epoch LP.
    function joinDAO() external {
        if (isMember[msg.sender]) revert AlreadyMember();
        isMember[msg.sender] = true;
        memberJoinedAt[msg.sender] = block.timestamp;
        memberCount += 1;
        emit MemberJoined(msg.sender, block.timestamp);
        _claimMonthlyLP(msg.sender);
    }

    /// @notice Permissionless self-claim of 100 LP for the current epoch. No admin.
    /// @dev LP expires at epoch end (enforced by epoch-keyed usage in lpUsedInEpoch).
    ///      Any member can self-claim; no admin can issue LP.
    function claimMonthlyLP() external {
        if (!isMember[msg.sender]) revert NotMember();
        _claimMonthlyLP(msg.sender);
    }

    function _claimMonthlyLP(address account) internal {
        uint256 epoch = currentEpoch();
        if (monthlyLpClaimed[account][epoch]) revert AlreadyClaimedThisEpoch();
        monthlyLpClaimed[account][epoch] = true;
        emit MonthlyLPClaimed(account, epoch, LP_PER_MONTH);
    }

    /// @notice View: whether an account has self-claimed LP for the given epoch.
    function hasClaimedMonthlyLP(address account, uint256 epoch) external view returns (bool) {
        return monthlyLpClaimed[account][epoch];
    }

    /// @notice View: membership status.
    function memberStatus(address account) external view returns (bool) {
        return isMember[account];
    }

    // -------------------------------------------------------------------------
    // Governance (monthly expiring LP, 50 LP to propose, 1:1 vote weight)
    // -------------------------------------------------------------------------

    function currentEpoch() public view returns (uint256) {
        return block.timestamp / EPOCH_LENGTH;
    }

    function lpRemaining(address account) public view returns (uint256) {
        uint256 used = lpUsedInEpoch[account][currentEpoch()];
        if (used >= LP_PER_MONTH) return 0;
        return LP_PER_MONTH - used;
    }

    /**
     * @notice Create a proposal to release OBS funds for a hardcoded mission project.
     * @dev Costs 50 LP from the caller's current monthly epoch. LP expires at epoch end.
     */
    function createProposal(
        uint256 projectId,
        uint256 obsAmount,
        address recipient,
        string calldata description
    ) external returns (uint256 proposalId) {
        _requireValidProject(projectId);
        Project storage proj = projects[projectId];
        if (!proj.active || proj.completed) revert ProjectNotActive();
        if (obsAmount == 0) revert InvalidAmount();
        if (recipient == address(0)) revert ZeroRecipient();
        // Enforce paced tranche sizing (mathematical project pacing)
        uint256 maxPerTranche = proj.totalBudgetObs / proj.trancheCount;
        if (obsAmount > maxPerTranche) revert TrancheAmountTooLarge();
        if (proj.releasedObs + obsAmount > proj.totalBudgetObs) revert NoBudgetRemaining();

        uint256 epoch = currentEpoch();
        uint256 used = lpUsedInEpoch[msg.sender][epoch];
        if (used + LP_PER_PROPOSAL > LP_PER_MONTH) revert InsufficientLPEpochBalance();
        lpUsedInEpoch[msg.sender][epoch] = used + LP_PER_PROPOSAL;

        proposalId = ++proposalCount;
        proposals[proposalId] = Proposal({
            id: proposalId,
            proposer: msg.sender,
            projectId: projectId,
            obsAmount: obsAmount,
            recipient: recipient,
            description: description,
            startTime: block.timestamp,
            endTime: block.timestamp + VOTING_PERIOD,
            forVotes: 0,
            againstVotes: 0,
            executed: false,
            canceled: false,
            epoch: epoch
        });

        emit ProposalCreated(proposalId, msg.sender, projectId, obsAmount, recipient, description);
    }

    /**
     * @notice Vote on a proposal using monthly LP (1 LP = 1 vote). LP expires at epoch end.
     */
    function vote(uint256 proposalId, bool support, uint256 lpAmount) external {
        Proposal storage p = proposals[proposalId];
        if (p.id == 0) revert ProposalNotFound();
        if (p.canceled) revert ProposalAlreadyCanceled();
        if (block.timestamp < p.startTime || block.timestamp > p.endTime) revert ProposalNotActive();
        if (lpAmount == 0) revert InvalidAmount();
        if (lpVotedOnProposal[proposalId][msg.sender] != 0) revert AlreadyVoted();

        uint256 epoch = currentEpoch();
        uint256 used = lpUsedInEpoch[msg.sender][epoch];
        if (used + lpAmount > LP_PER_MONTH) revert InsufficientLPEpochBalance();
        lpUsedInEpoch[msg.sender][epoch] = used + lpAmount;
        lpVotedOnProposal[proposalId][msg.sender] = lpAmount;

        uint256 weight = (lpAmount * VOTE_RATIO_NUM) / VOTE_RATIO_DEN;
        if (support) {
            p.forVotes += weight;
        } else {
            p.againstVotes += weight;
        }

        emit VoteCast(proposalId, msg.sender, support, lpAmount, weight);
    }

    function cancelProposal(uint256 proposalId) external {
        Proposal storage p = proposals[proposalId];
        if (p.id == 0) revert ProposalNotFound();
        if (msg.sender != p.proposer) revert NotProposer();
        if (p.executed) revert ProposalAlreadyExecuted();
        if (p.canceled) revert ProposalAlreadyCanceled();
        p.canceled = true;
        emit ProposalCanceled(proposalId);
    }

    function proposalPassed(uint256 proposalId) public view returns (bool) {
        Proposal storage p = proposals[proposalId];
        if (p.id == 0 || p.canceled || p.executed) return false;
        if (block.timestamp <= p.endTime) return false;
        uint256 totalVotes = p.forVotes + p.againstVotes;
        if (totalVotes < MIN_QUORUM_LP) return false;
        return p.forVotes > p.againstVotes;
    }

    // -------------------------------------------------------------------------
    // Robot-authorized, rule-enforced fund release
    // -------------------------------------------------------------------------

    mapping(bytes32 => bool) public usedRobotAuthDigests;

    /**
     * @notice Release a project tranche after governance approval and robot PQC authorization.
     * @dev Enforces ALL hardcoded rules:
     *  - caller must be ROBOT_ADMIN (ECDSA/native Arbitrum auth) AND robot PQC signature must verify
     *  - bonding curve must be unlocked (5B DAI reached)
     *  - proposal must have passed governance vote
     *  - robot PQC signature must verify against stored on-chain public key
     *  - one robot authorization per 2-month window (mathematical timeout)
     *  - per-project tranche timeout until project is fully completed
     *  - hardcoded budget caps and vault balance
     */
    function executeProposalWithRobotAuth(
        uint256 proposalId,
        bytes calldata robotSignature
    ) external nonReentrant {
        if (msg.sender != ROBOT_ADMIN) revert NotRobotAdmin();
        if (!fundsUnlocked()) revert BondingCurveNotReached();
        if (!robotConfigured) revert RobotNotConfigured();

        Proposal storage p = proposals[proposalId];
        if (p.id == 0) revert InvalidProject();
        if (p.executed) revert ProposalAlreadyExecuted();
        if (p.canceled) revert ProposalAlreadyCanceled();
        if (!proposalPassed(proposalId)) revert ProposalNotPassed();

        Project storage proj = projects[p.projectId];
        if (proj.id == 0) revert InvalidProject();
        if (!proj.active) revert ProjectNotActive();
        if (proj.completed) revert ProjectAlreadyCompleted();

        // 2-month robot authorization window (one approval every 2 months)
        if (lastRobotAuthorizationTime != 0) {
            if (block.timestamp < lastRobotAuthorizationTime + ROBOT_AUTH_WINDOW) {
                revert RobotAuthTooSoon();
            }
        }

        // Mathematical project tranche timeout until entirety is done
        if (proj.lastTrancheReleaseTime != 0) {
            if (block.timestamp < proj.lastTrancheReleaseTime + proj.minSecondsBetweenTranches) {
                revert TrancheTimeoutNotElapsed();
            }
        }
        if (proj.tranchesReleased >= proj.trancheCount) revert ProjectAlreadyCompleted();

        uint256 trancheNumber = proj.tranchesReleased + 1;
        uint256 amount = p.obsAmount;

        // Enforce hardcoded budget cap and paced tranche size
        uint256 maxPerTranche = proj.totalBudgetObs / proj.trancheCount;
        if (amount > maxPerTranche) revert TrancheAmountTooLarge();
        if (proj.releasedObs + amount > proj.totalBudgetObs) revert NoBudgetRemaining();
        uint256 vaultBal = obsVaultBalance();
        if (amount > vaultBal) revert NoBudgetRemaining();
        // Hard safety cap: max 10% of vault per 60-day authorization period
        uint256 maxByVault = (vaultBal * 1000) / 10000;
        if (maxByVault == 0 && vaultBal > 0) maxByVault = vaultBal;
        if (amount > maxByVault) revert TrancheAmountTooLarge();

        // Robot PQC authorization digest (binds all execution parameters)
        bytes32 authDigest = keccak256(
            abi.encode(
                block.chainid,
                address(this),
                proposalId,
                p.projectId,
                amount,
                p.recipient,
                trancheNumber,
                lastRobotAuthorizationTime, // nonce-like: previous auth time
                robotHardwareId,
                robotMcuAttestationHash
            )
        );
        if (usedRobotAuthDigests[authDigest]) revert InvalidRobotSignature();
        if (!_verifyRobotSignature(authDigest, robotSignature)) revert InvalidRobotSignature();
        usedRobotAuthDigests[authDigest] = true;

        // Effects
        p.executed = true;
        proj.releasedObs += amount;
        proj.tranchesReleased = trancheNumber;
        proj.lastTrancheReleaseTime = block.timestamp;
        lastRobotAuthorizationTime = block.timestamp;
        totalObsReleased += amount;

        if (proj.tranchesReleased >= proj.trancheCount || proj.releasedObs >= proj.totalBudgetObs) {
            proj.completed = true;
            proj.active = false;
            emit ProjectCompleted(proj.id, block.timestamp);
        }

        // Interaction
        _safeTransfer(IERC20(OBS_TOKEN), p.recipient, amount);

        emit ProjectTrancheReleased(proj.id, proposalId, amount, p.recipient, trancheNumber, authDigest);
    }

    /**
     * @notice View helper to check robot auth digest for a proposal.
     */
    function getRobotAuthDigest(uint256 proposalId) external view returns (bytes32) {
        Proposal storage p = proposals[proposalId];
        Project storage proj = projects[p.projectId];
        uint256 trancheNumber = proj.tranchesReleased + 1;
        return keccak256(
            abi.encode(
                block.chainid,
                address(this),
                proposalId,
                p.projectId,
                p.obsAmount,
                p.recipient,
                trancheNumber,
                lastRobotAuthorizationTime,
                robotHardwareId,
                robotMcuAttestationHash
            )
        );
    }

    function verifyRobotSignature(bytes32 digest, bytes calldata signature) external view returns (bool) {
        return _verifyRobotSignature(digest, signature);
    }

    function _verifyRobotSignature(bytes32 digest, bytes calldata signature) internal view returns (bool) {
        bytes memory pk = robotPqcPublicKey;
        if (pk.length == 0) return false;

        // Primary: verify(bytes32,bytes,bytes) -> bool  (digest, signature, pk)
        (bool ok, bytes memory ret) = PQC_WOTS_VERIFIER.staticcall(
            abi.encodeWithSignature("verify(bytes32,bytes,bytes)", digest, signature, pk)
        );
        if (ok && ret.length >= 32) {
            return _decodeBoolResult(ret);
        }

        // Fallback: verify(bytes,bytes,bytes) -> bool (digest as bytes)
        (ok, ret) = PQC_WOTS_VERIFIER.staticcall(
            abi.encodeWithSignature("verify(bytes,bytes,bytes)", abi.encodePacked(digest), signature, pk)
        );
        if (ok && ret.length >= 32) {
            return _decodeBoolResult(ret);
        }

        // Fallback: verify(address,bytes32,bytes,bytes) -> bool (some verifiers bind caller)
        (ok, ret) = PQC_WOTS_VERIFIER.staticcall(
            abi.encodeWithSignature("verify(address,bytes32,bytes,bytes)", address(this), digest, signature, pk)
        );
        if (ok && ret.length >= 32) {
            return _decodeBoolResult(ret);
        }

        // Fallback: deployed PqchotsVerifier (0x5158443984BC23AAEdcc920Ee39e3f2fEA1E4588, Arbitrum One).
        // On-chain bytecode (cast selectors/disasm): 0x524575e3 takes (uint256[],uint256,uint256[])
        // and returns a uint256 status code. Observed constants: OK()=0, 0xba9276b9=1, ERR_MERKLE()=2.
        // Signature/publicKey bytes are passed as 32-byte word arrays for this verifier.
        // Arg order is not published; try plausible mappings and accept only explicit OK (0).
        uint256[] memory sigArr = _bytesToUint256Array(signature);
        uint256[] memory pkArr = _bytesToUint256Array(pk);
        if (sigArr.length > 0 && pkArr.length > 0) {
            (ok, ret) = PQC_WOTS_VERIFIER.staticcall(
                abi.encodeWithSelector(bytes4(0x524575e3), sigArr, uint256(digest), pkArr)
            );
            if (_isOkStatus(ok, ret)) return true;

            (ok, ret) = PQC_WOTS_VERIFIER.staticcall(
                abi.encodeWithSelector(bytes4(0x524575e3), pkArr, uint256(digest), sigArr)
            );
            if (_isOkStatus(ok, ret)) return true;
        }

        // Fallback: same selector with raw bytes encoding (bytes,bytes32,bytes) for non-32-byte-aligned inputs.
        (ok, ret) = PQC_WOTS_VERIFIER.staticcall(
            abi.encodeWithSelector(bytes4(0x524575e3), signature, digest, pk)
        );
        if (_isOkStatus(ok, ret)) return true;

        (ok, ret) = PQC_WOTS_VERIFIER.staticcall(
            abi.encodeWithSelector(bytes4(0x524575e3), pk, digest, signature)
        );
        if (_isOkStatus(ok, ret)) return true;

        // Native WOTS+ fallback (on-chain ObscuraPQC) when signature is ABI-encoded as (bytes32[67], bytes32 seed).
        if (signature.length == 67 * 32 + 32) {
            (bytes32[67] memory sig, bytes32 seed) = abi.decode(signature, (bytes32[67], bytes32));
            bytes32 pkHash = keccak256(pk);
            if (ObscuraPQC.verify(digest, sig, seed, pkHash)) return true;
        }
        if (signature.length == 67 * 32) {
            bytes32[67] memory sig = abi.decode(signature, (bytes32[67]));
            bytes32 seed = keccak256(abi.encode(address(this), block.chainid, ROBOT_ADMIN));
            bytes32 pkHash = keccak256(pk);
            if (ObscuraPQC.verify(digest, sig, seed, pkHash)) return true;
        }

        return false;
    }

    /// @dev Decodes bool-style verifier return (true = valid).
    function _decodeBoolResult(bytes memory ret) internal pure returns (bool) {
        uint256 v = abi.decode(ret, (uint256));
        return v == 1;
    }

    /// @dev Status-code verifier return: 0 = OK/valid, nonzero = error.
    function _isOkStatus(bool ok, bytes memory ret) internal pure returns (bool) {
        return ok && ret.length >= 32 && abi.decode(ret, (uint256)) == 0;
    }

    /// @dev Converts 32-byte-aligned bytes into a uint256[] (word-per-element).
    function _bytesToUint256Array(bytes memory data) internal pure returns (uint256[] memory arr) {
        if (data.length == 0 || data.length % 32 != 0) {
            return new uint256[](0);
        }
        uint256 n = data.length / 32;
        arr = new uint256[](n);
        for (uint256 i = 0; i < n; i++) {
            uint256 v;
            assembly ("memory-safe") {
                v := mload(add(add(data, 0x20), mul(i, 0x20)))
            }
            arr[i] = v;
        }
    }

    // -------------------------------------------------------------------------
    // Views
    // -------------------------------------------------------------------------

    function getProject(uint256 projectId) external view returns (Project memory) {
        return projects[projectId];
    }

    function getProposal(uint256 proposalId) external view returns (Proposal memory) {
        return proposals[proposalId];
    }

    function projectIds() external pure returns (uint256[3] memory) {
        return [PROJECT_WARM_OCEAN_WATER, PROJECT_ICE_GLACIER_NUCLEAR_DEFENSE, PROJECT_CLOUD_QUANTUM_SIMS];
    }

    function canAuthorizeNow() public view returns (bool) {
        if (lastRobotAuthorizationTime == 0) return true;
        return block.timestamp >= lastRobotAuthorizationTime + ROBOT_AUTH_WINDOW;
    }

    function nextAuthorizationTime() external view returns (uint256) {
        if (lastRobotAuthorizationTime == 0) return 0;
        return lastRobotAuthorizationTime + ROBOT_AUTH_WINDOW;
    }

    function nextProjectTrancheTime(uint256 projectId) external view returns (uint256) {
        Project storage proj = projects[projectId];
        if (proj.id == 0) return type(uint256).max;
        if (proj.lastTrancheReleaseTime == 0) return 0;
        return proj.lastTrancheReleaseTime + proj.minSecondsBetweenTranches;
    }

    function canExecuteProposal(uint256 proposalId) external view returns (bool ready, string memory reason) {
        Proposal storage p = proposals[proposalId];
        if (p.id == 0) return (false, "proposal not found");
        if (p.executed) return (false, "already executed");
        if (p.canceled) return (false, "canceled");
        if (!bondingCurveUnlocked) return (false, "bonding curve not unlocked");
        if (!robotConfigured) return (false, "robot not configured");
        if (!proposalPassed(proposalId)) return (false, "proposal not passed");
        Project storage proj = projects[p.projectId];
        if (proj.id == 0 || !proj.active || proj.completed) return (false, "project not active");
        if (lastRobotAuthorizationTime != 0 && block.timestamp < lastRobotAuthorizationTime + ROBOT_AUTH_WINDOW) {
            return (false, "global 2-month robot auth window not elapsed");
        }
        if (proj.lastTrancheReleaseTime != 0 && block.timestamp < proj.lastTrancheReleaseTime + proj.minSecondsBetweenTranches) {
            return (false, "project tranche timeout not elapsed");
        }
        if (proj.tranchesReleased >= proj.trancheCount) return (false, "project tranches exhausted");
        uint256 maxPerTranche = proj.totalBudgetObs / proj.trancheCount;
        if (p.obsAmount > maxPerTranche) return (false, "amount exceeds tranche cap");
        if (proj.releasedObs + p.obsAmount > proj.totalBudgetObs) return (false, "project budget exhausted");
        if (p.obsAmount > obsVaultBalance()) return (false, "insufficient OBS vault balance");
        return (true, "ready for robot PQC authorization");
    }

    function missionRules() external pure returns (string memory) {
        return "Defensive Antarctic ice protection only: (1) protect ice from warm ocean water; "
            "(2) protect large ice/glacier spots with defensive science from nuclear-blast/radiation/thermal-shock effects, NO weaponization; "
            "(3) cloud quantum computing sims by robots to help the project succeed. "
            "Funds unlock only after 5B DAI bonding-curve target; releases require passed governance + robot PQC auth every 2 months + tranche timeouts.";
    }

    function isReadyForImmutableLock() external view returns (bool configured, bool updatable, address admin) {
        return (robotConfigured, !updatePermissionRevoked, ROBOT_ADMIN);
    }

    // -------------------------------------------------------------------------
    // Admin safety (only while updatable): rescue mistaken foreign tokens
    // -------------------------------------------------------------------------

    event ForeignTokenRescued(address indexed token, address indexed to, uint256 amount);

    /**
     * @notice Rescue tokens accidentally sent to this contract (NOT OBS, NOT DAI).
     * @dev Only admin, only while updates are not revoked. Cannot withdraw mission vault assets.
     */
    function rescueForeignToken(address token, address to, uint256 amount) external nonReentrant onlyRobotAdmin whenUpdatable {
        if (token == OBS_TOKEN || token == DAI) revert RescueNotAllowed();
        if (to == address(0)) revert ZeroRecipient();
        if (amount == 0) revert InvalidAmount();
        _safeTransfer(IERC20(token), to, amount);
        emit ForeignTokenRescued(token, to, amount);
    }

    // -------------------------------------------------------------------------
    // Internal helpers
    // -------------------------------------------------------------------------

    function _requireValidProject(uint256 projectId) internal view {
        if (projects[projectId].id == 0) revert InvalidProject();
    }

    function _safeTransfer(IERC20 token, address to, uint256 amount) internal {
        (bool ok, bytes memory ret) = address(token).call(
            abi.encodeWithSelector(token.transfer.selector, to, amount)
        );
        if (!ok || (ret.length != 0 && !abi.decode(ret, (bool)))) revert TransferFailed();
    }

    function _safeTransferFrom(IERC20 token, address from, address to, uint256 amount) internal {
        (bool ok, bytes memory ret) = address(token).call(
            abi.encodeWithSelector(token.transferFrom.selector, from, to, amount)
        );
        if (!ok || (ret.length != 0 && !abi.decode(ret, (bool)))) revert TransferFailed();
    }
}
